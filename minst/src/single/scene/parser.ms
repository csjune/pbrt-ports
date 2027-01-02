use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image
use formats.image_io
use formats.nanovdb
use formats.ptex
use formats.pyramid
use formats.texture_io
use numeric.animated
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.spectrum
use render.bssrdf
use render.env_map
use render.film_camera
use render.intersection
use render.lights
use render.media
use render.realistic_cam
use render.shapes
use render.shapes_ext
use runtime.args_log
use scene.lexer
use scene.scene
use std.native as mem
use tables.rgb2spec_init
use tables.spectrum_data
use tables.storage as data

// Only explicit RGB literals use the current ColorSpace. The lexer converts
// named/tabulated spectra and blackbodies to linear sRGB. This also applies to
// built-in copper eta/k and preset BSSRDF coefficients, not to sibling RGBs.
fn literal_rgb_space(pl: usize, name: usize, active: usize) -> usize {
    let param: usize = lexer.pl_find(pl, name)
    if param == 0 {
        return 0
    }
    let kind: i32 = mem.load_i32(param)
    let cs: usize = if kind == 4 { active } else { 0 }
    return cs
}

fn parser_named_spec_rgb(name: usize, fb: rec.Vec3f) -> rec.Vec3f {
    let nf: usize = mem.stack(4, 4)
    let norm: usize = mem.stack(4, 4)
    mem.store_i32(nf, 0)
    mem.store_i32(norm, 0)
    let pairs: usize = spectrum_data.find_named_spectrum(name, nf, norm)
    let nf_v: i32 = mem.load_i32(nf)
    let ok0: bool = pairs != 0
    if !(ok0 && (nf_v >= 2)) {
        return fb
    }
    let rgb: rec.Vec3f = spectrum.spectrum_pairs_to_rgb(pairs, nf_v, 0)
    return rgb
}

// The parser arena expires after this directive. Keep every unpadded
// wavelength/value pair, or a negative built-in table ID, in scene storage.
fn new_spectrum_curve(param: usize, channel: i32, next: usize) -> usize {
    if param == 0 || mem.load_i32(param + layout.PBRT_PARAM_TYPE_KIND) != 8 {
        return 0
    }
    let name = mem.load_usize(param + layout.PBRT_PARAM_SVAL)
    let pairs = mem.load_usize(param + layout.PBRT_PARAM_FVALS)
    var n = mem.load_i32(param + layout.PBRT_PARAM_COUNT)
    var bytes: usize = 0
    if name != 0 {
        let id = spectrum_data.find_named_spectrum_id(name)
        if id < 0 {
            return 0
        }
        n = -1 - id
    } else {
        if pairs == 0 || n < 2 || (n & 1) != 0 {
            return 0
        }
        bytes = n as usize * 4
    }
    let node = ffi.lml_alloc_zero_with_hugepage_hint((layout.PBRT_CURVE_PAIRS + bytes) as i64)
    if node != 0 {
        mem.store_usize(node, next)
        mem.store_i32(node + layout.PBRT_CURVE_CHANNEL, channel)
        mem.store_i32(node + layout.PBRT_CURVE_COUNT, n)
        if bytes != 0 {
            mem.copy(node + layout.PBRT_CURVE_PAIRS, pairs, bytes)
        }
    }
    return node
}

// A constant texture owns an immutable, separately allocated curve. Keep
// only a list node that survives growth of both texture and material arrays.
fn attach_material_curve(ctx: usize, mat: usize, param: usize, channel: i32) -> bool {
    if param == 0 {
        return false
    }
    let head = mat + layout.PBRT_MATERIAL_SPECTRA
    let next = mem.load_usize(head)
    var node: usize = 0
    if ctx != 0 && mem.load_i32(param + layout.PBRT_PARAM_TYPE_KIND) == 7 {
        let table = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_TEXTURES)
        let count = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_TEXTURES)
        let id = name_table_find(table, count, mem.load_usize(param + layout.PBRT_PARAM_SVAL))
        let sc = mem.load_usize(ctx)
        if id < 0 || id >= mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES) {
            return false
        }
        let tex = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES) + id as usize * layout.PBRT_TEXTURE_SIZE
        let curve = mem.load_usize(tex + layout.PBRT_TEXTURE_EXTRA)
        if mem.load_i32(tex + layout.PBRT_TEXTURE_KIND) != 13 || curve == 0 {
            return false
        }
        node = ffi.lml_alloc_zero_with_hugepage_hint((layout.PBRT_CURVE_PAIRS + 8) as i64)
        if node != 0 {
            // A zero count identifies the borrowed constant texture.
            mem.store_usize(node, next)
            mem.store_i32(node + layout.PBRT_CURVE_CHANNEL, channel)
            mem.store_usize(node + layout.PBRT_CURVE_PAIRS, curve)
        }
    } else {
        node = new_spectrum_curve(param, channel, next)
    }
    if node != 0 {
        mem.store_usize(head, node)
    }
    return node != 0
}

// Reserve -2-id for named conductor tables. A user curve lives only
// in its own material channel and cannot collide with a built-in ID.
// Negative tags cannot be mistaken for texture indices. Missing parameters
// use the corresponding copper curve independently; explicit RGB stays RGB.
fn conductor_curve(ctx: usize, param: usize, fallback: usize, mat: usize, channel: i32) -> i32 {
    var key: usize = 0
    if param == 0 {
        key = fallback
    } else {
        let kind: i32 = mem.load_i32(param)
        let name: usize = mem.load_usize(param + layout.PBRT_PARAM_SVAL)
        if kind != 8 || name == 0 {
            attach_material_curve(ctx, mat, param, channel)
            return -1
        }
        key = name
    }
    let id: i32 = spectrum_data.find_named_spectrum_id(key)
    return -2 - id
}

// Bit 8 signals dispersion. The curve owns its full count or named ID.
fn parser_pack_spectral_eta(pl: usize, key: usize, mat: usize) {
    if attach_material_curve(0, mat, lexer.pl_find(pl, key), 2) {
        let flags = mat + layout.PBRT_MATERIAL_REMAP_ROUGHNESS
        mem.store_i32(flags, (mem.load_i32(flags) & 1) | 256)
    }
}

fn fnv1a_32(s: usize) -> i32 {
    var i: i64 = 0
    var h: i32 = -2128831035
    loop {
        let c: u8 = mem.load_u8(s + i as usize)
        if c == 0 {
            break
        }
        let h2: i32 = (h ^ c as i32) * 16777619
        let i1: i64 = i + 1
        i = i1
        h = h2
    }
    return h
}

fn name_table_put(arr_p: usize, cnt_p: usize, cap_p: usize, name: usize, id: i32) {
    if name == 0 {
        return
    }
    let arr: usize = mem.load_usize(arr_p)
    let cnt: i32 = mem.load_i32(cnt_p)
    let cap: i32 = mem.load_i32(cap_p)
    let cnt_p1: i32 = cnt + 1
    let load2: i32 = cnt_p1 << 1
    let no_arr: bool = arr == 0
    var cur: usize = 0
    var cur_cap: i32 = 0
    if no_arr || (load2 > cap) {
        if cap >= 268435456 {
            return
        }
        let z: bool = cap <= 0
        let ncap: i32 = if z { 32 } else { cap << 1 }
        let narr: usize = ffi.lml_alloc_zero_with_hugepage_hint((ncap as u32 as i64 + 1) << 4)
        if narr == 0 {
            return
        }
        mem.store_i32(narr + layout.PBRT_NAME_ENTRY_ID, ncap)
        let has_o: bool = arr != 0
        if has_o && (cap > 0) {
            let nmask: i32 = ncap - 1
            var ri: i32 = 0
            while !(ri >= cap) {
                let oe: usize = arr + (ri + 1) as u32 as i64 as usize * layout.PBRT_NAME_ENTRY_SIZE
                let oen: usize = mem.load_usize(oe + layout.PBRT_NAME_ENTRY_NAME)
                if oen != 0 {
                    let oei: i32 = mem.load_i32(oe + layout.PBRT_NAME_ENTRY_ID)
                    let oeh: i32 = mem.load_i32(oe + layout.PBRT_NAME_ENTRY_FNV1A_32)
                    let pos0: i32 = oeh & nmask
                    var pos: i32 = pos0
                    var ne: usize = 0
                    var nen_p: usize = 0
                    loop {
                        ne = narr + (pos + 1) as u32 as i64 as usize * layout.PBRT_NAME_ENTRY_SIZE
                        nen_p = ne + layout.PBRT_NAME_ENTRY_NAME
                        let nen: usize = mem.load_usize(nen_p)
                        if nen == 0 {
                            break
                        }
                        let pos_n: i32 = (pos + 1) & nmask
                        pos = pos_n
                    }
                    mem.store_usize(nen_p, oen)
                    mem.store_i32(ne + layout.PBRT_NAME_ENTRY_ID, oei)
                    mem.store_i32(ne + layout.PBRT_NAME_ENTRY_FNV1A_32, oeh)
                }
                let ri1: i32 = ri + 1
                ri = ri1
            }
        }
        ffi.lml_free(arr)
        mem.store_usize(arr_p, narr)
        mem.store_i32(cap_p, ncap)
        cur = narr
        cur_cap = ncap
    } else {
        cur = arr
        cur_cap = cap
    }
    let mask: i32 = cur_cap - 1
    let h: i32 = fnv1a_32(name)
    let idx0: i32 = h & mask
    var idx: i32 = idx0
    var ep: usize = 0
    var np: usize = 0
    var exit_probe_loop: i32 = 0
    loop {
        ep = cur + (idx + 1) as u32 as i64 as usize * layout.PBRT_NAME_ENTRY_SIZE
        np = ep + layout.PBRT_NAME_ENTRY_NAME
        let en: usize = mem.load_usize(np)
        if en == 0 {
            exit_probe_loop = 0
            break
        }
        let eh: i32 = mem.load_i32(ep + layout.PBRT_NAME_ENTRY_FNV1A_32)
        if eh == h {
            let eq: i32 = ffi.lml_str_eq(en, name)
            if eq != 0 {
                exit_probe_loop = 1
                break
            }
        }
        let idx_n: i32 = (idx + 1) & mask
        idx = idx_n
    }
    if exit_probe_loop != 0 {
        mem.store_i32(ep + layout.PBRT_NAME_ENTRY_ID, id)
        return
    }
    let dup: usize = scene.strdup(name)
    if dup == 0 {
        return
    }
    mem.store_usize(np, dup)
    mem.store_i32(ep + layout.PBRT_NAME_ENTRY_ID, id)
    mem.store_i32(ep + layout.PBRT_NAME_ENTRY_FNV1A_32, h)
    mem.store_i32(cnt_p, cnt_p1)
}

fn name_table_find(arr: usize, cnt: i32, name: usize) -> i32 {
    let bad0: bool = name == 0
    let bad1: bool = arr == 0
    let bad2: bool = cnt <= 0
    if (bad0 || bad1) || bad2 {
        return -1
    }
    let cap: i32 = mem.load_i32(arr + layout.PBRT_NAME_ENTRY_ID)
    if cap <= 0 {
        return -1
    }
    let mask: i32 = cap - 1
    let h: i32 = fnv1a_32(name)
    let idx0: i32 = h & mask
    var idx: i32 = idx0
    var ep: usize = 0
    var exit_loop: i32 = 0
    loop {
        ep = arr + (idx + 1) as u32 as i64 as usize * layout.PBRT_NAME_ENTRY_SIZE
        let en: usize = mem.load_usize(ep + layout.PBRT_NAME_ENTRY_NAME)
        if en == 0 {
            exit_loop = 0
            break
        }
        let eh: i32 = mem.load_i32(ep + layout.PBRT_NAME_ENTRY_FNV1A_32)
        if eh == h {
            let eq: i32 = ffi.lml_str_eq(en, name)
            if eq != 0 {
                exit_loop = 1
                break
            }
        }
        let idx_n: i32 = (idx + 1) & mask
        idx = idx_n
    }
    if exit_loop == 0 {
        return -1
    }
    let id: i32 = mem.load_i32(ep + layout.PBRT_NAME_ENTRY_ID)
    return id
}

fn name_table_free(arr: usize, cnt: i32) {
    if arr == 0 {
        return
    }
    let cap: i32 = mem.load_i32(arr + layout.PBRT_NAME_ENTRY_ID)
    var i: i32 = 0
    while !(i >= cap) {
        let ep: usize = arr + (i + 1) as u32 as i64 as usize * layout.PBRT_NAME_ENTRY_SIZE
        let en: usize = mem.load_usize(ep + layout.PBRT_NAME_ENTRY_NAME)
        ffi.lml_free(en)
        let i1: i32 = i + 1
        i = i1
    }
    ffi.lml_free(arr)
}

fn mip_cache_hash(path: usize, wrap: i32, fmode: i32, max_an: f32, is_lin: i32, gamma: f32) -> i32 {
    let h0: i32 = fnv1a_32(path)
    let az: bool = max_an == 0.0 as f32
    let ab: i32 = if az { 0 } else { mem.f32_bits(max_an) as i32 }
    let x4: i32 = ((((((h0 ^ wrap) * 16777619) ^ fmode) * 16777619) ^ ab) * 16777619) ^ is_lin
    let gb: i32 = mem.f32_bits(gamma) as i32
    let h4: i32 = ((x4 * 16777619) ^ gb) * 16777619
    return h4 ^ (h4 as u32 >> 16 as u32) as i32
}

fn mip_ht_insert_one(ht: usize, mask: i32, h: i32, idx_p1: i32) {
    let p0: i32 = h & mask
    var pos: i32 = p0
    var sp: usize = 0
    loop {
        sp = ht + pos as u32 as i64 as usize * 4
        let v: i32 = mem.load_i32(sp)
        if v == 0 {
            break
        }
        let pos_n: i32 = (pos + 1) & mask
        pos = pos_n
    }
    mem.store_i32(sp, idx_p1)
}

fn mip_cache_find(ctx: usize, path: usize, wrap: i32, fmode: i32, max_an: f32, is_lin: i32, gamma: f32) -> usize {
    if path == 0 {
        return 0
    }
    let arr: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_MIP_CACHE)
    let cnt: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_MIP_MAPS)
    let ht: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_MIP_HASH)
    let hcap: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_MIP_HASH_CAPACITY)
    let no_a: bool = arr == 0
    if no_a || (cnt <= 0) {
        return 0
    }
    let has_ht: bool = ht != 0
    if !(has_ht && (hcap > 0)) {
        var i: i32 = 0
        var exit_lin_loop: i32 = 0
        var lep: usize = 0
        loop {
            if i >= cnt {
                exit_lin_loop = 0
                break
            }
            lep = arr + i as i64 as usize * layout.MIP_CACHE_ENTRY_SIZE
            let lew: i32 = mem.load_i32(lep + layout.MIP_CACHE_ENTRY_WRAP)
            let lef: i32 = mem.load_i32(lep + layout.MIP_CACHE_ENTRY_FMODE)
            let lea: f32 = mem.load_f32(lep + layout.MIP_CACHE_ENTRY_MAX_ANISO)
            let lel: i32 = mem.load_i32(lep + layout.MIP_CACHE_ENTRY_IS_LINEAR)
            let lok_w: bool = lew == wrap
            let lok_f: bool = lef == fmode
            let lok_a: bool = lea == max_an
            let lok_l: bool = lel == is_lin && mem.load_f32(lep + layout.MIP_CACHE_ENTRY_GAMMA) == gamma
            let lok_wf: bool = lok_w && lok_f
            if lok_wf && (lok_a && lok_l) {
                let lepath: usize = mem.load_usize(lep + layout.MIP_CACHE_ENTRY_PATH)
                if lepath != 0 {
                    let leq: i32 = ffi.lml_str_eq(lepath, path)
                    if leq != 0 {
                        exit_lin_loop = 1
                        break
                    }
                }
            }
            let i1: i32 = i + 1
            i = i1
        }
        if exit_lin_loop == 0 {
            return 0
        }
        let lmm: usize = mem.load_usize(lep + layout.MIP_CACHE_ENTRY_MM)
        return lmm
    }
    let mask: i32 = hcap - 1
    let h: i32 = mip_cache_hash(path, wrap, fmode, max_an, is_lin, gamma)
    let pos0: i32 = h & mask
    var pos: i32 = pos0
    var exit_ht_loop: i32 = 0
    var ep: usize = 0
    loop {
        let slv: i32 = mem.load_i32(ht + pos as u32 as i64 as usize * 4)
        if slv == 0 {
            exit_ht_loop = 0
            break
        }
        ep = arr + (slv - 1) as u32 as i64 as usize * layout.MIP_CACHE_ENTRY_SIZE
        let ew: i32 = mem.load_i32(ep + layout.MIP_CACHE_ENTRY_WRAP)
        let ef: i32 = mem.load_i32(ep + layout.MIP_CACHE_ENTRY_FMODE)
        let ea: f32 = mem.load_f32(ep + layout.MIP_CACHE_ENTRY_MAX_ANISO)
        let el: i32 = mem.load_i32(ep + layout.MIP_CACHE_ENTRY_IS_LINEAR)
        let ok_w: bool = ew == wrap
        let ok_f: bool = ef == fmode
        let ok_a: bool = ea == max_an
        let ok_l: bool = el == is_lin && mem.load_f32(ep + layout.MIP_CACHE_ENTRY_GAMMA) == gamma
        let ok_wf: bool = ok_w && ok_f
        if ok_wf && (ok_a && ok_l) {
            let epath: usize = mem.load_usize(ep + layout.MIP_CACHE_ENTRY_PATH)
            if epath != 0 {
                let eq: i32 = ffi.lml_str_eq(epath, path)
                if eq != 0 {
                    exit_ht_loop = 1
                    break
                }
            }
        }
        let pos_n: i32 = (pos + 1) & mask
        pos = pos_n
    }
    if exit_ht_loop == 0 {
        return 0
    }
    let mm: usize = mem.load_usize(ep + layout.MIP_CACHE_ENTRY_MM)
    return mm
}

fn mip_cache_put(ctx: usize, path: usize, wrap: i32, fmode: i32, max_an: f32, mm: usize, is_lin: i32, gamma: f32) -> i32 {
    let b0: bool = path == 0
    if b0 || (mm == 0) {
        return 0
    }
    let ap: usize = ctx + layout.PBRT_PARSE_CTX_MIP_CACHE
    let np: usize = ctx + layout.PBRT_PARSE_CTX_N_MIP_MAPS
    let cp: usize = ctx + layout.PBRT_PARSE_CTX_CAP_MIP_MAPS
    let arr: usize = mem.load_usize(ap)
    let cnt: i32 = mem.load_i32(np)
    let cap: i32 = mem.load_i32(cp)
    let need0: bool = cnt >= cap
    var cur: usize = 0
    if need0 || (arr == 0) {
        if cap >= 1073741823 {
            return 0
        }
        let z: bool = cap <= 0
        let ncap: i32 = if z { 16 } else { cap << 1 }
        let esz: i64 = layout.MIP_CACHE_ENTRY_SIZE as i64
        let narr: usize = ffi.lml_alloc_zero_with_hugepage_hint(ncap as u32 as i64 * esz)
        if narr == 0 {
            return 0
        }
        let has_o: bool = arr != 0
        if has_o && (cnt > 0) {
            mem.copy(narr, arr, (cnt as u32 as i64 * esz) as usize)
        }
        ffi.lml_free(arr)
        mem.store_usize(ap, narr)
        mem.store_i32(cp, ncap)
        cur = narr
    } else {
        cur = arr
    }
    let dup: usize = scene.strdup(path)
    if dup == 0 {
        return 0
    }
    let dst: usize = cur + cnt as i64 as usize * layout.MIP_CACHE_ENTRY_SIZE
    mem.store_usize(dst + layout.MIP_CACHE_ENTRY_PATH, dup)
    mem.store_i32(dst + layout.MIP_CACHE_ENTRY_WRAP, wrap)
    mem.store_i32(dst + layout.MIP_CACHE_ENTRY_FMODE, fmode)
    mem.store_f32(dst + layout.MIP_CACHE_ENTRY_MAX_ANISO, max_an)
    mem.store_usize(dst + layout.MIP_CACHE_ENTRY_MM, mm)
    mem.store_i32(dst + layout.MIP_CACHE_ENTRY_USED, 0)
    mem.store_i32(dst + layout.MIP_CACHE_ENTRY_DECODE_OK, 0)
    mem.store_i32(dst + layout.MIP_CACHE_ENTRY_IS_LINEAR, is_lin)
    mem.store_f32(dst + layout.MIP_CACHE_ENTRY_GAMMA, gamma)
    let cnt1: i32 = cnt + 1
    mem.store_i32(np, cnt1)
    let htp: usize = ctx + layout.PBRT_PARSE_CTX_MIP_HASH
    let hcp: usize = ctx + layout.PBRT_PARSE_CTX_MIP_HASH_CAPACITY
    let ht: usize = mem.load_usize(htp)
    let hcap: i32 = mem.load_i32(hcp)
    let load2: i32 = cnt1 << 1
    let ht_n: bool = ht == 0
    if !(ht_n || (load2 > hcap)) {
        let hmask: i32 = hcap - 1
        let hh: i32 = mip_cache_hash(dup, wrap, fmode, max_an, is_lin, gamma)
        mip_ht_insert_one(ht, hmask, hh, cnt1)
        return 1
    }
    if hcap >= 268435456 {
        return 1
    }
    let hc_z: bool = hcap <= 0
    let nhc0: i32 = if hc_z { 32 } else { hcap << 1 }
    var nhc: i32 = nhc0
    while !(nhc >= load2) {
        let nhc_n: i32 = nhc << 1
        nhc = nhc_n
    }
    let nht: usize = ffi.lml_alloc_zero_with_hugepage_hint(nhc as u32 as i64 << 2)
    if nht == 0 {
        return 1
    }
    let nmask: i32 = nhc - 1
    var ri: i32 = 0
    while !(ri >= cnt1) {
        let re: usize = cur + ri as u32 as i64 as usize * layout.MIP_CACHE_ENTRY_SIZE
        let r_path: usize = mem.load_usize(re + layout.MIP_CACHE_ENTRY_PATH)
        let r_w: i32 = mem.load_i32(re + layout.MIP_CACHE_ENTRY_WRAP)
        let r_f: i32 = mem.load_i32(re + layout.MIP_CACHE_ENTRY_FMODE)
        let r_a: f32 = mem.load_f32(re + layout.MIP_CACHE_ENTRY_MAX_ANISO)
        let r_l: i32 = mem.load_i32(re + layout.MIP_CACHE_ENTRY_IS_LINEAR)
        let rh: i32 = mip_cache_hash(r_path, r_w, r_f, r_a, r_l, mem.load_f32(re + layout.MIP_CACHE_ENTRY_GAMMA))
        mip_ht_insert_one(nht, nmask, rh, ri + 1)
        let ri1: i32 = ri + 1
        ri = ri1
    }
    ffi.lml_free(ht)
    mem.store_usize(htp, nht)
    mem.store_i32(hcp, nhc)
    return 1
}

fn mip_cache_free(ctx: usize) {
    let ap: usize = ctx + layout.PBRT_PARSE_CTX_MIP_CACHE
    let np: usize = ctx + layout.PBRT_PARSE_CTX_N_MIP_MAPS
    let cp: usize = ctx + layout.PBRT_PARSE_CTX_CAP_MIP_MAPS
    let htp: usize = ctx + layout.PBRT_PARSE_CTX_MIP_HASH
    let ht: usize = mem.load_usize(htp)
    ffi.lml_free(ht)
    mem.store_usize(htp, 0)
    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_MIP_HASH_CAPACITY, 0)
    let arr: usize = mem.load_usize(ap)
    let cnt: i32 = mem.load_i32(np)
    if arr == 0 {
        return
    }
    var i: i32 = 0
    while !(i >= cnt) {
        let epp: usize = (arr + i as i64 as usize * layout.MIP_CACHE_ENTRY_SIZE) + layout.MIP_CACHE_ENTRY_PATH
        let epath: usize = mem.load_usize(epp)
        ffi.lml_free(epath)
        let i1: i32 = i + 1
        i = i1
    }
    ffi.lml_free(arr)
    mem.store_usize(ap, 0)
    mem.store_i32(np, 0)
    mem.store_i32(cp, 0)
}

fn ply_queue_push(ctx: usize, path_owned: usize, ctm: usize, proto: usize, mesh_idx: i32, skip_xform: i32) -> i32 {
    if path_owned == 0 {
        return 0
    }
    let ap: usize = ctx + layout.PBRT_PARSE_CTX_PLY_QUEUE
    let np: usize = ctx + layout.PBRT_PARSE_CTX_N_PLY
    let cp: usize = ctx + layout.PBRT_PARSE_CTX_CAP_PLY
    let arr: usize = mem.load_usize(ap)
    let cnt: i32 = mem.load_i32(np)
    let cap: i32 = mem.load_i32(cp)
    let need0: bool = cnt >= cap
    var cur: usize = 0
    if need0 || (arr == 0) {
        if cap >= 1073741823 {
            return 0
        }
        let z: bool = cap <= 0
        let ncap: i32 = if z { 32 } else { cap << 1 }
        let esz: i64 = layout.DEFERRED_PLY_SIZE as i64
        let narr: usize = ffi.lml_alloc_zero_with_hugepage_hint(ncap as u32 as i64 * esz)
        if narr == 0 {
            return 0
        }
        let has_o: bool = arr != 0
        if has_o && (cnt > 0) {
            mem.copy(narr, arr, (cnt as u32 as i64 * esz) as usize)
        }
        ffi.lml_free(arr)
        mem.store_usize(ap, narr)
        mem.store_i32(cp, ncap)
        cur = narr
    } else {
        cur = arr
    }
    let dst: usize = cur + cnt as i64 as usize * layout.DEFERRED_PLY_SIZE
    codec.write_lml_ply_tri_quad_mesh(dst + layout.DEFERRED_PLY_PENDING, rec.zero_lml_ply_tri_quad_mesh())
    mem.store_usize(dst + layout.DEFERRED_PLY_PATH, path_owned)
    mem.store_usize(dst + layout.DEFERRED_PLY_LOCATION, 0)
    mem.copy(dst + layout.DEFERRED_PLY_CTM, ctm, layout.TRANSFORM_SIZE as i64 as usize)
    mem.store_usize(dst + layout.DEFERRED_PLY_PROTO, proto)
    mem.store_i32(dst + layout.DEFERRED_PLY_MESH_IDX, mesh_idx)
    mem.store_i32(dst + layout.DEFERRED_PLY_FLAGS, skip_xform)
    mem.store_i32(np, cnt + 1)
    return 1
}

fn ply_queue_free(ctx: usize) {
    let ap: usize = ctx + layout.PBRT_PARSE_CTX_PLY_QUEUE
    let np: usize = ctx + layout.PBRT_PARSE_CTX_N_PLY
    let cp: usize = ctx + layout.PBRT_PARSE_CTX_CAP_PLY
    let arr: usize = mem.load_usize(ap)
    let cnt: i32 = mem.load_i32(np)
    if arr == 0 {
        return
    }
    var i: i32 = 0
    while !(i >= cnt) {
        let e = arr + i as usize * layout.DEFERRED_PLY_SIZE
        ffi.lml_free(mem.load_usize(e + layout.DEFERRED_PLY_PATH))
        ffi.lml_free(mem.load_usize(e + layout.DEFERRED_PLY_LOCATION))
        let i1: i32 = i + 1
        i = i1
    }
    ffi.lml_free(arr)
    mem.store_usize(ap, 0)
    mem.store_i32(np, 0)
    mem.store_i32(cp, 0)
}

fn load_ply_worker(start: i64, end: i64, tid: i32, job: usize) {
    let tmp_mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let sc: usize = mem.load_usize(job + layout.PLY_JOB_CTX_SCENE)
    let entries: usize = mem.load_usize(job + layout.PLY_JOB_CTX_ENTRIES)
    let msz: i64 = layout.PBRT_TRI_MESH_SIZE as i64
    var i: i64 = start
    while !(i >= end) {
        var visit_xform: bool = false
        var pending = false
        let e: usize = entries + i as usize * layout.DEFERRED_PLY_SIZE
        let ctm: usize = e + layout.DEFERRED_PLY_CTM
        let ctm_m: usize = ctm + layout.TRANSFORM_MATRIX
        let pr_p: usize = e + layout.DEFERRED_PLY_PROTO
        let mi_p: usize = e + layout.DEFERRED_PLY_MESH_IDX
        let sx_p: usize = e + layout.DEFERRED_PLY_FLAGS
        let path: usize = mem.load_usize(e + layout.DEFERRED_PLY_PATH)
        mem.fill(tmp_mesh, 0, msz as usize)
        let sx: i32 = mem.load_i32(sx_p)
        if (sx & 1) != 0 {
            visit_xform = read_displaced_ply(path, tmp_mesh)
        } else {
            let tq = e + layout.DEFERRED_PLY_PENDING
            if read_ply_faces(path, tq, false) {
                let nq = mem.load_i32(tq + layout.LML_PLY_TRI_QUAD_MESH_N_QUADS)
                if nq == 0 {
                    visit_xform = take_triangles(tmp_mesh, tq)
                    ffi.lml_ply_triquad_free(tq)
                } else {
                    pending = true
                }
            }
        }
        if visit_xform {
            var visit_commit_chk_neg: bool = false
            let pnv: i32 = mem.load_i32(tmp_mesh + layout.PBRT_TRI_MESH_N_VERTS)
            let pnt: i32 = mem.load_i32(tmp_mesh + layout.PBRT_TRI_MESH_N_TRIS)
            let pP_buf: usize = mem.load_usize(tmp_mesh + layout.PBRT_TRI_MESH_POSITIONS)
            let pN_buf: usize = mem.load_usize(tmp_mesh + layout.PBRT_TRI_MESH_NORMALS)
            let pUV_buf: usize = mem.load_usize(tmp_mesh + layout.PBRT_TRI_MESH_UV)
            let pI_buf: usize = mem.load_usize(tmp_mesh + layout.PBRT_TRI_MESH_INDICES)
            let sx_raw: i32 = mem.load_i32(sx_p)
            let skip_xf: i32 = sx_raw & 1
            let ply_do_neg: bool = (sx_raw & 2) != 0
            let want_xf: bool = skip_xf == 0
            let has_pv0: bool = pnv > 0
            if (has_pv0 && (pP_buf != 0)) && want_xf {
                let ctm_mi: usize = ctm + layout.TRANSFORM_INVERSE
                let has_pN: bool = pN_buf != 0
                let pnv64: i64 = pnv as i64
                let mr0: rec.F32x4 = codec.read_f32x4(ctm_m + layout.SQUARE_MATRIX4_ROWS)
                let mr1: rec.F32x4 = codec.read_f32x4(ctm_m + layout.SQUARE_MATRIX4_ROWS + 16)
                let mr2: rec.F32x4 = codec.read_f32x4(ctm_m + layout.SQUARE_MATRIX4_ROWS + 32)
                let mr3: rec.F32x4 = codec.read_f32x4(ctm_m + layout.SQUARE_MATRIX4_ROWS + 48)
                let ne0: rec.Flagx4 = vec.une_f32x4_to_flagx4(mr0, rec.F32x4 { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
                let ne1: rec.Flagx4 = vec.une_f32x4_to_flagx4(mr1, rec.F32x4 { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
                let ne2: rec.Flagx4 = vec.une_f32x4_to_flagx4(mr2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32, w: 0.0 as f32 })
                let ne3: rec.Flagx4 = vec.une_f32x4_to_flagx4(mr3, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 1.0 as f32 })
                let o01: rec.Flagx4 = vec.or_flagx4(ne0, ne1)
                if vec.pack_flagx4(vec.or_flagx4(o01, vec.or_flagx4(ne2, ne3))) == 0 {
                    visit_commit_chk_neg = true
                } else {
                    let is_aff: bool = vec.pack_flagx4(ne3) == 0
                    if is_aff {
                        let t01_lo: rec.F32x4 = vec.swizzle_f32x4_0_4_1_5(mr0, mr1)
                        let t01_hi: rec.F32x4 = vec.swizzle_f32x4_2_6_3_7(mr0, mr1)
                        let t23_lo: rec.F32x4 = vec.swizzle_f32x4_0_4_1_5(mr2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
                        let t23_hi: rec.F32x4 = vec.swizzle_f32x4_2_6_3_7(mr2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
                        let mc0: rec.F32x4 = vec.swizzle_f32x4_0_1_4_5(t01_lo, t23_lo)
                        let mc1: rec.F32x4 = vec.swizzle_f32x4_2_3_6_7(t01_lo, t23_lo)
                        let mc2: rec.F32x4 = vec.swizzle_f32x4_0_1_4_5(t01_hi, t23_hi)
                        let mc3: rec.F32x4 = vec.swizzle_f32x4_2_3_6_7(t01_hi, t23_hi)
                        if has_pN {
                            let ir0: rec.F32x4 = codec.read_f32x4(ctm_mi + layout.SQUARE_MATRIX4_ROWS)
                            let ir1: rec.F32x4 = codec.read_f32x4(ctm_mi + layout.SQUARE_MATRIX4_ROWS + 16)
                            let ir2: rec.F32x4 = codec.read_f32x4(ctm_mi + layout.SQUARE_MATRIX4_ROWS + 32)
                            var pni: i64 = 0
                            loop {
                                let pnpp: usize = pP_buf + pni as usize * layout.VEC3F_SIZE
                                let pnp0: rec.Vec3f = codec.read_vec3f(pnpp)
                                let pnvx0: rec.F32x4 = rec.F32x4 { x: pnp0.x, y: 0.0, z: 0.0, w: 0.0 }
                                let pnvx: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(pnvx0, rec.zero_f32x4())
                                let pnvy0: rec.F32x4 = rec.F32x4 { x: pnp0.y, y: 0.0, z: 0.0, w: 0.0 }
                                let pnvy: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(pnvy0, rec.zero_f32x4())
                                let pnvz0: rec.F32x4 = rec.F32x4 { x: pnp0.z, y: 0.0, z: 0.0, w: 0.0 }
                                let pnvz: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(pnvz0, rec.zero_f32x4())
                                let pnw0_mul: rec.F32x4 = vec.fmul_f32x4(mc0, pnvx)
                                let pnw1: rec.F32x4 = vec.fadd_f32x4(pnw0_mul, vec.fmul_f32x4(mc1, pnvy))
                                let pnw2: rec.F32x4 = vec.fadd_f32x4(vec.fadd_f32x4(pnw1, vec.fmul_f32x4(mc2, pnvz)), mc3)
                                let pnr0: rec.Vec3f = rec.Vec3f { x: pnw2.x, y: 0.0, z: 0.0 }
                                let pnr1: rec.Vec3f = vec.with_vec3f_1(pnr0, pnw2.y)
                                let pnr2: rec.Vec3f = vec.with_vec3f_2(pnr1, pnw2.z)
                                codec.write_vec3f(pnpp, pnr2)
                                let pnnp: usize = pN_buf + pni as usize * layout.VEC3F_SIZE
                                let pnn0: rec.Vec3f = codec.read_vec3f(pnnp)
                                let nnvx0: rec.F32x4 = rec.F32x4 { x: pnn0.x, y: 0.0, z: 0.0, w: 0.0 }
                                let nnvx: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(nnvx0, rec.zero_f32x4())
                                let nnvy0: rec.F32x4 = rec.F32x4 { x: pnn0.y, y: 0.0, z: 0.0, w: 0.0 }
                                let nnvy: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(nnvy0, rec.zero_f32x4())
                                let nnvz0: rec.F32x4 = rec.F32x4 { x: pnn0.z, y: 0.0, z: 0.0, w: 0.0 }
                                let nnvz: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(nnvz0, rec.zero_f32x4())
                                let nnw0: rec.F32x4 = vec.fmul_f32x4(ir0, nnvx)
                                let nnw1: rec.F32x4 = vec.fadd_f32x4(nnw0, vec.fmul_f32x4(ir1, nnvy))
                                let nnw2: rec.F32x4 = vec.fadd_f32x4(nnw1, vec.fmul_f32x4(ir2, nnvz))
                                let nnr0: rec.Vec3f = rec.Vec3f { x: nnw2.x, y: 0.0, z: 0.0 }
                                let nnr1: rec.Vec3f = vec.with_vec3f_1(nnr0, nnw2.y)
                                let nnr2: rec.Vec3f = vec.with_vec3f_2(nnr1, nnw2.z)
                                codec.write_vec3f(pnnp, nnr2)
                                let pni1: i64 = pni + 1
                                if !(pni1 < pnv64) {
                                    break
                                }
                                pni = pni1
                            }
                            visit_commit_chk_neg = true
                        } else {
                            var api: i64 = 0
                            loop {
                                let app: usize = pP_buf + api as usize * layout.VEC3F_SIZE
                                let ap0: rec.Vec3f = codec.read_vec3f(app)
                                let apvx0: rec.F32x4 = rec.F32x4 { x: ap0.x, y: 0.0, z: 0.0, w: 0.0 }
                                let apvx: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(apvx0, rec.zero_f32x4())
                                let apvy0: rec.F32x4 = rec.F32x4 { x: ap0.y, y: 0.0, z: 0.0, w: 0.0 }
                                let apvy: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(apvy0, rec.zero_f32x4())
                                let apvz0: rec.F32x4 = rec.F32x4 { x: ap0.z, y: 0.0, z: 0.0, w: 0.0 }
                                let apvz: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(apvz0, rec.zero_f32x4())
                                let apw0_mul: rec.F32x4 = vec.fmul_f32x4(mc0, apvx)
                                let apw1: rec.F32x4 = vec.fadd_f32x4(apw0_mul, vec.fmul_f32x4(mc1, apvy))
                                let apw2: rec.F32x4 = vec.fadd_f32x4(vec.fadd_f32x4(apw1, vec.fmul_f32x4(mc2, apvz)), mc3)
                                let apr0: rec.Vec3f = rec.Vec3f { x: apw2.x, y: 0.0, z: 0.0 }
                                let apr1: rec.Vec3f = vec.with_vec3f_1(apr0, apw2.y)
                                let apr2: rec.Vec3f = vec.with_vec3f_2(apr1, apw2.z)
                                codec.write_vec3f(app, apr2)
                                let api1: i64 = api + 1
                                if !(api1 < pnv64) {
                                    break
                                }
                                api = api1
                            }
                        }
                    } else {
                        var vi: i32 = 0
                        loop {
                            let vi64: i64 = vi as i64
                            let pv_p: usize = pP_buf + vi64 as usize * layout.VEC3F_SIZE
                            let pv0: rec.Vec3f = codec.read_vec3f(pv_p)
                            let pvw: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, pv0)
                            codec.write_vec3f(pv_p, pvw)
                            if has_pN {
                                let pn_p: usize = pN_buf + vi64 as usize * layout.VEC3F_SIZE
                                let pn0: rec.Vec3f = codec.read_vec3f(pn_p)
                                let pnw: rec.Vec3f = linalg_shims.xform_apply_normal(ctm, pn0)
                                codec.write_vec3f(pn_p, pnw)
                            }
                            let vi1: i32 = vi + 1
                            if !(vi1 < pnv) {
                                break
                            }
                            vi = vi1
                        }
                        visit_commit_chk_neg = true
                    }
                }
            } else {
                visit_commit_chk_neg = true
            }
            if visit_commit_chk_neg {
                let cn_has_n0: bool = pN_buf != 0
                if ply_do_neg && (cn_has_n0 && (pnv > 0)) {
                    var nni: i32 = 0
                    loop {
                        let nnp: usize = pN_buf + nni as i64 as usize * layout.VEC3F_SIZE
                        let nnv: rec.Vec3f = codec.read_vec3f(nnp)
                        let nnv_neg: rec.Vec3f = linalg_shims.vec3_neg(nnv)
                        codec.write_vec3f(nnp, nnv_neg)
                        let nni1: i32 = nni + 1
                        if !(nni1 < pnv) {
                            break
                        }
                        nni = nni1
                    }
                }
            }
            let pr: usize = mem.load_usize(pr_p)
            let mi: i32 = mem.load_i32(mi_p)
            var marr: usize = 0
            if pr != 0 {
                let pm_arr: usize = mem.load_usize(pr + layout.PBRT_PROTO_MESHES)
                marr = pm_arr
            } else {
                let sm_arr: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
                marr = sm_arr
            }
            if marr != 0 {
                let dst: usize = marr + mi as i64 as usize * layout.PBRT_TRI_MESH_SIZE
                mem.store_i32(dst + layout.PBRT_TRI_MESH_N_VERTS, pnv)
                mem.store_i32(dst + layout.PBRT_TRI_MESH_N_TRIS, pnt)
                mem.store_usize(dst + layout.PBRT_TRI_MESH_POSITIONS, pP_buf)
                mem.store_usize(dst + layout.PBRT_TRI_MESH_NORMALS, pN_buf)
                mem.store_usize(dst + layout.PBRT_TRI_MESH_UV, pUV_buf)
                mem.store_usize(dst + layout.PBRT_TRI_MESH_INDICES, pI_buf)
                set_face_map_flag(dst, shapes_ext.tri_has_faces(tmp_mesh))
            } else {
                ffi.lml_free(pP_buf)
                ffi.lml_free(pN_buf)
                ffi.lml_free(pUV_buf)
                ffi.lml_free(pI_buf)
                mem.store_i32(sx_p, -1)
            }
        } else if !pending {
            // A negative flag reports failure to the serial merge, never from a worker.
            mem.store_i32(sx_p, -1)
        }
        let i1: i64 = i + 1
        i = i1
    }
}

fn finalize_deferred_plys(ctx: usize) -> bool {
    let job: usize = mem.stack(layout.PLY_JOB_CTX_SIZE, 8)
    let arr: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_PLY_QUEUE)
    let cnt: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_PLY)
    let no_a: bool = arr == 0
    if no_a || (cnt <= 0) {
        return true
    }
    let sc: usize = mem.load_usize(ctx)
    mem.store_usize(job + layout.PLY_JOB_CTX_SCENE, sc)
    mem.store_usize(job + layout.PLY_JOB_CTX_ENTRIES, arr)
    var idx: i32 = 0
    if cnt == 1 {
        load_ply_worker(0, 1, 0, job)
        idx = 0
    } else {
        ffi.lml_parallel_for(0, cnt as i64, 1, mem.function(load_ply_worker), job)
        idx = 0
    }
    // Report in input order. Finish the merge to consume pending quad buffers.
    var all_loaded = true
    loop {
        let e: usize = arr + idx as u32 as i64 as usize * layout.DEFERRED_PLY_SIZE
        let tq: usize = e + layout.DEFERRED_PLY_PENDING
        let nq: i32 = mem.load_i32(tq + layout.LML_PLY_TRI_QUAD_MESH_N_QUADS)
        if mem.load_i32(e + layout.DEFERRED_PLY_FLAGS) < 0 {
            directive_error(e + layout.DEFERRED_PLY_LOCATION, mem.literal("Cannot read PLY file "))
            args_log.err_value(mem.load_usize(e + layout.DEFERRED_PLY_PATH))
            args_log.err_value(mem.literal("\n"))
            all_loaded = false
        } else if nq != 0 {
            let pr: usize = mem.load_usize(e + layout.DEFERRED_PLY_PROTO)
            let mid: i32 = mem.load_i32(e + layout.DEFERRED_PLY_MESH_IDX)
            let is_proto: bool = pr != 0
            let mp: usize = if is_proto { pr + layout.PBRT_PROTO_MESHES } else { sc + layout.PBRT_SCENE_MESHES }
            let meshes: usize = mem.load_usize(mp)
            let mesh: usize = meshes + mid as u32 as i64 as usize * layout.PBRT_TRI_MESH_SIZE
            install_ply(ctx, pr, e + layout.DEFERRED_PLY_CTM, mesh, tq, false)
        }
        let inc: i32 = idx + 1
        if !(inc as u32 < cnt as u32) {
            break
        }
        idx = inc
    }
    return all_loaded
}

fn mark_tex_id(used: usize, n_tex: i32, tid: i32) {
    let ge0: bool = tid >= 0
    if !(ge0 && (tid < n_tex)) {
        return
    }
    mem.store_u8(used + tid as i64 as usize, 1)
}

fn decode_tex_worker(start: i64, end: i64, tid: i32, job: usize) {
    let options: usize = mem.stack(16, 8)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let entries: usize = mem.load_usize(job + layout.TEX_JOB_CTX_ENTRIES)
    let live_ids: usize = mem.load_usize(job + layout.TEX_JOB_CTX_LIVE_IDS)
    let isz: i64 = layout.PBRT_IMAGE_SIZE as i64
    var i: i64 = start
    while !(i >= end) {
        let idx: i32 = mem.load_i32(live_ids + i as usize * 4)
        let e: usize = entries + idx as i64 as usize * layout.MIP_CACHE_ENTRY_SIZE
        let eo_p: usize = e + layout.MIP_CACHE_ENTRY_DECODE_OK
        let path: usize = mem.load_usize(e + layout.MIP_CACHE_ENTRY_PATH)
        let wrap: i32 = mem.load_i32(e + layout.MIP_CACHE_ENTRY_WRAP)
        let fmode: i32 = mem.load_i32(e + layout.MIP_CACHE_ENTRY_FMODE)
        let max_an: f32 = mem.load_f32(e + layout.MIP_CACHE_ENTRY_MAX_ANISO)
        let mm: usize = mem.load_usize(e + layout.MIP_CACHE_ENTRY_MM)
        let flags: i32 = mem.load_i32(e + layout.MIP_CACHE_ENTRY_IS_LINEAR)
        let is_lin: i32 = flags & 1
        mem.fill(img, 0, isz as usize)
        mem.store_f32(options, mem.load_f32(e + layout.MIP_CACHE_ENTRY_GAMMA))
        mem.store_i32(options + 8, 0)
        let iok: i32 = image_io.texture_read(path, img, is_lin, options)
        if iok != 0 {
            var built: i32 = 0
            if flags == 3 {
                mem.store_i32(img + layout.PBRT_IMAGE_ENCODING, 0)
                built = image.normalmap_take(mm, img)
            } else {
                if is_lin == 0 { image.image_convert_to_srgb(img) }
                let gamma: f32 = mem.load_f32(options)
                let keep_alpha: bool = mem.load_i32(options + 8) != 0
                built = pyramid.build(mm, img, wrap, fmode, max_an, gamma, keep_alpha)
            }
            ffi.lml_img_free(img)
            if built != 0 {
                mem.store_i32(eo_p, 1)
            }
        }
        let i1: i64 = i + 1
        i = i1
    }
}

fn finalize_deferred_textures(ctx: usize) {
    let job: usize = mem.stack(layout.TEX_JOB_CTX_SIZE, 8)
    let entries: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_MIP_CACHE)
    let n_cache: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_MIP_MAPS)
    let no_e: bool = entries == 0
    if no_e || (n_cache <= 0) {
        return
    }
    let sc: usize = mem.load_usize(ctx)
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let n_tex: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
    let small_sc: bool = n_cache <= 4
    let no_texs: bool = texs == 0
    if small_sc || (no_texs || (n_tex <= 0)) {
        var ma_i: i32 = 0
        while !(ma_i >= n_cache) {
            let ma_up: usize = entries + ma_i as i64 as usize * layout.MIP_CACHE_ENTRY_SIZE + layout.MIP_CACHE_ENTRY_USED
            mem.store_i32(ma_up, 1)
            let ma_i1: i32 = ma_i + 1
            ma_i = ma_i1
        }
    } else {
        let used: usize = ffi.lml_alloc_zero_with_hugepage_hint(n_tex as i64)
        if used == 0 {
            var fb_i: i32 = 0
            while !(fb_i >= n_cache) {
                let fb_up: usize = entries + fb_i as i64 as usize * layout.MIP_CACHE_ENTRY_SIZE + layout.MIP_CACHE_ENTRY_USED
                mem.store_i32(fb_up, 1)
                let fb_i1: i32 = fb_i + 1
                fb_i = fb_i1
            }
        } else {
            let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
            let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
            if mats != 0 {
                var mi: i32 = 0
                while !(mi >= n_mats) {
                    let mat: usize = mats + mi as i64 as usize * layout.PBRT_MATERIAL_SIZE
                    let m1p: usize = mat + layout.PBRT_MATERIAL_TEXTURE0
                    let m2p: usize = mat + layout.PBRT_MATERIAL_TEXTURE1
                    let m3p: usize = mat + layout.PBRT_MATERIAL_TEXTURE2
                    let mk: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_KIND)
                    let m17: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let disp_b: i32 = (m17 as u32 >> 4 as u32) as i32 & 16383
                    if disp_b as u32 > 0 as u32 {
                        mark_tex_id(used, n_tex, disp_b - 1)
                    }
                    let nmap_b: i32 = (m17 as u32 >> 18 as u32) as i32 & 16383
                    if nmap_b as u32 > 0 as u32 {
                        mark_tex_id(used, n_tex, nmap_b - 1)
                    }
                    if mk == 9 {
                        let amt_tid: i32 = mem.load_i32(m3p)
                        mark_tex_id(used, n_tex, amt_tid)
                    } else {
                        if mk == 3 {
                            let dt_r: i32 = mem.load_i32(m1p)
                            let dt_t: i32 = mem.load_i32(m2p)
                            mark_tex_id(used, n_tex, dt_r)
                            mark_tex_id(used, n_tex, dt_t)
                        } else {
                            var visit_mat_cond: bool = false
                            var visit_mat_ref: bool = false
                            let is_cd: bool = mk == 4
                            if is_cd || (mk == 5) {
                                let thickness: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_TEXTURE3)
                                let g: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_TEXTURE4)
                                mark_tex_id(used, n_tex, thickness)
                                mark_tex_id(used, n_tex, g)
                                if is_cd {
                                    let cd_r: i32 = mem.load_i32(m1p)
                                    let cd_ru: i32 = mem.load_i32(m2p)
                                    let cd_rv: i32 = mem.load_i32(m3p)
                                    mark_tex_id(used, n_tex, cd_r)
                                    mark_tex_id(used, n_tex, cd_ru)
                                    mark_tex_id(used, n_tex, cd_rv)
                                } else {
                                    let cc_bottom: rec.I32I32F32Result = codec.read_i32_i32_f32_result(mat + layout.PBRT_MATERIAL_LAYER_PARAMS + 12)
                                    mark_tex_id(used, n_tex, cc_bottom.a)
                                    mark_tex_id(used, n_tex, cc_bottom.b)
                                    visit_mat_cond = true
                                }
                            } else {
                                if mk == 1 {
                                    visit_mat_cond = true
                                } else {
                                    let is_hair: bool = mk == 7
                                    if !(is_hair || (mk == 11)) {
                                        visit_mat_ref = true
                                    }
                                }
                            }
                            if visit_mat_cond {
                                let cc_top: rec.I32I32F32Result = codec.read_i32_i32_f32_result(mat + layout.PBRT_MATERIAL_LAYER_PARAMS)
                                mark_tex_id(used, n_tex, cc_top.a)
                                mark_tex_id(used, n_tex, cc_top.b)
                                visit_mat_ref = true
                            }
                            if visit_mat_ref {
                                let ref_tid: i32 = mem.load_i32(m1p)
                                mark_tex_id(used, n_tex, ref_tid)
                            }
                        }
                    }
                    let mi1: i32 = mi + 1
                    mi = mi1
                }
            }
            let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
            let n_meshes: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES)
            if meshes != 0 {
                var si: i32 = 0
                while !(si >= n_meshes) {
                    let mf8p: usize = meshes + si as i64 as usize * layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_REVERSE_ORIENT
                    let mf8: i32 = mem.load_i32(mf8p)
                    let ab: i32 = (mf8 as u32 >> 1 as u32) as i32
                    if ab as u32 > 0 as u32 {
                        mark_tex_id(used, n_tex, ab - 1)
                    }
                    let si1: i32 = si + 1
                    si = si1
                }
            }
            let wshapes: usize = mem.load_usize(sc + layout.PBRT_SCENE_SHAPES)
            let n_wshapes: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_SHAPES)
            if wshapes != 0 {
                var wsi: i32 = 0
                while !(wsi >= n_wshapes) {
                    let wsi64: i64 = wsi as i64
                    let wskp: usize = wshapes + wsi64 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_KIND
                    let wsk: i32 = mem.load_i32(wskp)
                    if wsk == 3 {
                        let ws11p: usize = wshapes + wsi64 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_REVERSE_ORIENT
                        let ws11: i32 = mem.load_i32(ws11p)
                        let wsab: i32 = (ws11 as u32 >> 1 as u32) as i32
                        if wsab as u32 > 0 as u32 {
                            mark_tex_id(used, n_tex, wsab - 1)
                        }
                    }
                    let wsi1: i32 = wsi + 1
                    wsi = wsi1
                }
            }
            let aux: usize = mem.load_usize(sc + layout.PBRT_SCENE_ACCEL_AUX)
            if aux != 0 {
                let prs: usize = mem.load_usize(aux + layout.PBRT_SCENE_AUX_PROTOTYPES)
                let n_prs: i32 = mem.load_i32(aux + layout.PBRT_SCENE_AUX_N_PROTOTYPES)
                if prs != 0 {
                    var pi: i32 = 0
                    while !(pi >= n_prs) {
                        let pr: usize = mem.load_usize(prs + pi as i64 as usize * 8)
                        if pr != 0 {
                            let pms: usize = mem.load_usize(pr + layout.PBRT_PROTO_MESHES)
                            let npms: i32 = mem.load_i32(pr + layout.PBRT_PROTO_N_MESHES)
                            if pms != 0 {
                                var pmi: i32 = 0
                                while !(pmi >= npms) {
                                    let pmf8p: usize = pms + pmi as i64 as usize * layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_REVERSE_ORIENT
                                    let pmf8: i32 = mem.load_i32(pmf8p)
                                    let pab: i32 = (pmf8 as u32 >> 1 as u32) as i32
                                    if pab as u32 > 0 as u32 {
                                        mark_tex_id(used, n_tex, pab - 1)
                                    }
                                    let pmi1: i32 = pmi + 1
                                    pmi = pmi1
                                }
                            }
                            let pshs: usize = mem.load_usize(pr + layout.PBRT_PROTO_SHAPES)
                            let npshs: i32 = mem.load_i32(pr + layout.PBRT_PROTO_N_SHAPES)
                            if pshs != 0 {
                                var psi: i32 = 0
                                while !(psi >= npshs) {
                                    let psi64: i64 = psi as i64
                                    let pskp: usize = pshs + psi64 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_KIND
                                    let psk: i32 = mem.load_i32(pskp)
                                    if psk == 3 {
                                        let ps11p: usize = pshs + psi64 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_REVERSE_ORIENT
                                        let ps11: i32 = mem.load_i32(ps11p)
                                        let psab: i32 = (ps11 as u32 >> 1 as u32) as i32
                                        if psab as u32 > 0 as u32 {
                                            mark_tex_id(used, n_tex, psab - 1)
                                        }
                                    }
                                    let psi1: i32 = psi + 1
                                    psi = psi1
                                }
                            }
                        }
                        let pi1: i32 = pi + 1
                        pi = pi1
                    }
                }
            }
            let dq_arr: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_DISPLACEMENT_QUEUE)
            let dq_cnt: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_DISPLACEMENTS)
            let has_dq0: bool = dq_arr != 0
            if has_dq0 && (dq_cnt > 0) {
                var dqi: i32 = 0
                loop {
                    let dq_tp: usize = dq_arr + dqi as i64 as usize * layout.DEFERRED_DISP_SIZE + layout.DEFERRED_DISP_DISP_TID
                    let dq_tid: i32 = mem.load_i32(dq_tp)
                    mark_tex_id(used, n_tex, dq_tid)
                    let dqi1: i32 = dqi + 1
                    if !(dqi1 < dq_cnt) {
                        break
                    }
                    dqi = dqi1
                }
            }
            var ti: i32 = 0
            var chg: i32 = 0
            loop {
                if ti >= n_tex {
                    if chg == 0 {
                        break
                    }
                    ti = 0
                    chg = 0
                    continue
                }
                let ti64: i64 = ti as i64
                let uv: u8 = mem.load_u8(used + ti64 as usize)
                var chg_n: i32 = 0
                if uv != 0 {
                    let tx: usize = texs + ti64 as usize * layout.PBRT_TEXTURE_SIZE
                    let tk: i32 = mem.load_i32(tx + layout.PBRT_TEXTURE_KIND)
                    let ge2: bool = tk >= 2
                    if ge2 && (tk <= 11) {
                        let pd_ptr: usize = mem.load_usize(tx + layout.PBRT_TEXTURE_EXTRA)
                        if pd_ptr != 0 {
                            let c0: i32 = mem.load_i32(pd_ptr + layout.PBRT_PROC_TEX_DATA_TEX_A)
                            let c1: i32 = mem.load_i32(pd_ptr + layout.PBRT_PROC_TEX_DATA_TEX_B)
                            let c2: i32 = mem.load_i32(pd_ptr + layout.PBRT_PROC_TEX_DATA_TEX_C)
                            let ok0_a: bool = c0 >= 0
                            var chg_a: i32 = 0
                            if ok0_a && (c0 < n_tex) {
                                let u0p: usize = used + c0 as i64 as usize
                                let u0v: u8 = mem.load_u8(u0p)
                                let new0: bool = u0v == 0
                                mem.store_u8(u0p, 1)
                                let chg0: i32 = if new0 { 1 } else { chg }
                                chg_a = chg0
                            } else {
                                chg_a = chg
                            }
                            let ok1_a: bool = c1 >= 0
                            var chg_b: i32 = 0
                            if ok1_a && (c1 < n_tex) {
                                let u1p: usize = used + c1 as i64 as usize
                                let u1v: u8 = mem.load_u8(u1p)
                                let new1: bool = u1v == 0
                                mem.store_u8(u1p, 1)
                                let chg1: i32 = if new1 { 1 } else { chg_a }
                                chg_b = chg1
                            } else {
                                chg_b = chg_a
                            }
                            let ok2_a: bool = c2 >= 0
                            if ok2_a && (c2 < n_tex) {
                                let u2p: usize = used + c2 as i64 as usize
                                let u2v: u8 = mem.load_u8(u2p)
                                let new2: bool = u2v == 0
                                mem.store_u8(u2p, 1)
                                let chg2: i32 = if new2 { 1 } else { chg_b }
                                chg_n = chg2
                            } else {
                                chg_n = chg_b
                            }
                        } else {
                            chg_n = chg
                        }
                    } else {
                        chg_n = chg
                    }
                } else {
                    chg_n = chg
                }
                let ti1: i32 = ti + 1
                ti = ti1
                chg = chg_n
            }
            var pt_i: i32 = 0
            while !(pt_i >= n_tex) {
                let pt64: i64 = pt_i as i64
                let puv: u8 = mem.load_u8(used + pt64 as usize)
                if puv != 0 {
                    let ptx: usize = texs + pt64 as usize * layout.PBRT_TEXTURE_SIZE
                    let ptk: i32 = mem.load_i32(ptx + layout.PBRT_TEXTURE_KIND)
                    let ptmm: usize = mem.load_usize(ptx + layout.PBRT_TEXTURE_MIP_MAP)
                    let is_im: bool = ptk == 1
                    if is_im && (ptmm != 0) {
                        var ci: i32 = 0
                        var exit_pe_find: i32 = 0
                        var ci64: i64 = 0
                        loop {
                            if ci >= n_cache {
                                exit_pe_find = 0
                                break
                            }
                            ci64 = ci as i64
                            let em_p: usize = entries + ci64 as usize * layout.MIP_CACHE_ENTRY_SIZE + layout.MIP_CACHE_ENTRY_MM
                            let emm: usize = mem.load_usize(em_p)
                            if emm == ptmm {
                                exit_pe_find = 1
                                break
                            }
                            let ci1: i32 = ci + 1
                            ci = ci1
                        }
                        if exit_pe_find != 0 {
                            let eu_p: usize = entries + ci64 as usize * layout.MIP_CACHE_ENTRY_SIZE + layout.MIP_CACHE_ENTRY_USED
                            mem.store_i32(eu_p, 1)
                        }
                    }
                }
                let pt_i1: i32 = pt_i + 1
                pt_i = pt_i1
            }
            ffi.lml_free(used)
        }
    }
    let live_ids: usize = ffi.lml_alloc_zero_with_hugepage_hint(n_cache as i64 << 2)
    if live_ids != 0 {
        var li_i: i32 = 0
        var n_live: i32 = 0
        while !(li_i >= n_cache) {
            let lu_p: usize = entries + li_i as i64 as usize * layout.MIP_CACHE_ENTRY_SIZE + layout.MIP_CACHE_ENTRY_USED
            let lu: i32 = mem.load_i32(lu_p)
            var n_live_n: i32 = 0
            if lu != 0 {
                mem.store_i32(live_ids + n_live as i64 as usize * 4, li_i)
                let nl1: i32 = n_live + 1
                n_live_n = nl1
            } else {
                n_live_n = n_live
            }
            let li_i1: i32 = li_i + 1
            li_i = li_i1
            n_live = n_live_n
        }
        if n_live > 0 {
            image_io.ensure_io_hooks()
            mem.store_usize(job + layout.TEX_JOB_CTX_ENTRIES, entries)
            mem.store_usize(job + layout.TEX_JOB_CTX_LIVE_IDS, live_ids)
            if n_live == 1 {
                decode_tex_worker(0, 1, 0, job)
            } else {
                ffi.lml_parallel_for(0, n_live as i64, 1, mem.function(decode_tex_worker), job)
            }
        }
        ffi.lml_free(live_ids)
    }
    if texs != 0 {
        var cti: i32 = 0
        while !(cti >= n_tex) {
            let ctx_t: usize = texs + cti as i64 as usize * layout.PBRT_TEXTURE_SIZE
            let ctkp: usize = ctx_t + layout.PBRT_TEXTURE_KIND
            let ctsp: usize = ctx_t + layout.PBRT_TEXTURE_FLAGS
            let ctmp: usize = ctx_t + layout.PBRT_TEXTURE_MIP_MAP
            let ctk: i32 = mem.load_i32(ctkp)
            let ctm: usize = mem.load_usize(ctmp)
            let ct_im: bool = ctk == 1
            if ct_im && (ctm != 0) {
                var cfi: i32 = 0
                var exit_ct_find: i32 = 0
                var cfi64: i64 = 0
                loop {
                    if cfi >= n_cache {
                        exit_ct_find = 0
                        break
                    }
                    cfi64 = cfi as i64
                    let cf_mp: usize = entries + cfi64 as usize * layout.MIP_CACHE_ENTRY_SIZE + layout.MIP_CACHE_ENTRY_MM
                    let cf_m: usize = mem.load_usize(cf_mp)
                    if cf_m == ctm {
                        exit_ct_find = 1
                        break
                    }
                    let cfi1: i32 = cfi + 1
                    cfi = cfi1
                }
                if exit_ct_find != 0 {
                    let cf_okp: usize = entries + cfi64 as usize * layout.MIP_CACHE_ENTRY_SIZE + layout.MIP_CACHE_ENTRY_DECODE_OK
                    let cf_ok: i32 = mem.load_i32(cf_okp)
                    if cf_ok == 0 {
                        mem.store_i32(ctkp, 0)
                        mem.store_i32(ctsp, 0)
                        mem.store_usize(ctmp, 0)
                    }
                }
            }
            let cti1: i32 = cti + 1
            cti = cti1
        }
    }
    var fi: i32 = 0
    while !(fi >= n_cache) {
        let fi64: i64 = fi as i64
        let f_okp: usize = entries + fi64 as usize * layout.MIP_CACHE_ENTRY_SIZE + layout.MIP_CACHE_ENTRY_DECODE_OK
        let f_ok: i32 = mem.load_i32(f_okp)
        if f_ok == 0 {
            let f_mp: usize = entries + fi64 as usize * layout.MIP_CACHE_ENTRY_SIZE + layout.MIP_CACHE_ENTRY_MM
            let f_m: usize = mem.load_usize(f_mp)
            ffi.lml_free(f_m)
            mem.store_usize(f_mp, 0)
        }
        let fi1: i32 = fi + 1
        fi = fi1
    }
}

fn lookup_shape_disp(ctx: usize, pl: usize, out_el: usize) -> i32 {
    let tname: usize = lexer.pl_get_tex_name(pl, mem.literal("displacement"))
    if tname == 0 {
        return -1
    }
    let nt_a: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_TEXTURES)
    let nt_n: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_TEXTURES)
    let tid: i32 = name_table_find(nt_a, nt_n, tname)
    if !(tid >= 0) {
        return -1
    }
    let el0: f32 = lexer.pl_get_float(pl, mem.literal("edgelength"), 1.0 as f32)
    let des: f32 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_DISPLACEMENT_EDGE_SCALE)
    let des_eff: f32 = if des > 0.0 as f32 { des } else { 1.0 as f32 }
    let el: f32 = el0 * des_eff
    if !(el > 0.0 as f32) {
        return -1
    }
    mem.store_f32(out_el, el)
    return tid
}

pub fn set_quick_render(v: i32) {
    mem.store_i32(data.quick_render(), v)
}

pub fn set_displacement_edge_scale(v: f32) {
    mem.store_f32(data.disp_edge_scale(), v)
}

fn disp_queue_push(ctx: usize, proto: usize, mesh_idx: i32, disp_tid: i32, edge_length: f32, has_ctm: i32, ctm: usize) -> i32 {
    let ap: usize = ctx + layout.PBRT_PARSE_CTX_DISPLACEMENT_QUEUE
    let np: usize = ctx + layout.PBRT_PARSE_CTX_N_DISPLACEMENTS
    let cp: usize = ctx + layout.PBRT_PARSE_CTX_CAP_DISPLACEMENTS
    let arr: usize = mem.load_usize(ap)
    let cnt: i32 = mem.load_i32(np)
    let cap: i32 = mem.load_i32(cp)
    let need0: bool = cnt >= cap
    var cur: usize = 0
    if need0 || (arr == 0) {
        if cap >= 1073741823 {
            return 0
        }
        let z: bool = cap <= 0
        let ncap: i32 = if z { 16 } else { cap << 1 }
        let esz: i64 = layout.DEFERRED_DISP_SIZE as i64
        let narr: usize = ffi.lml_alloc_zero_with_hugepage_hint(ncap as u32 as i64 * esz)
        if narr == 0 {
            return 0
        }
        let has_o: bool = arr != 0
        if has_o && (cnt > 0) {
            mem.copy(narr, arr, (cnt as u32 as i64 * esz) as usize)
        }
        ffi.lml_free(arr)
        mem.store_usize(ap, narr)
        mem.store_i32(cp, ncap)
        cur = narr
    } else {
        cur = arr
    }
    let dst: usize = cur + cnt as i64 as usize * layout.DEFERRED_DISP_SIZE
    let d5: usize = dst + layout.DEFERRED_DISP_CTM
    mem.store_usize(dst + layout.DEFERRED_DISP_PROTO, proto)
    mem.store_i32(dst + layout.DEFERRED_DISP_MESH_IDX, mesh_idx)
    mem.store_i32(dst + layout.DEFERRED_DISP_DISP_TID, disp_tid)
    mem.store_f32(dst + layout.DEFERRED_DISP_EDGE_LENGTH, edge_length)
    let use_c0: bool = has_ctm != 0
    let do_c: bool = use_c0 && (ctm != 0)
    mem.store_i32(dst + layout.DEFERRED_DISP_HAS_CTM, do_c as i32)
    if do_c {
        mem.copy(d5, ctm, layout.TRANSFORM_SIZE as i64 as usize)
    }
    mem.store_i32(np, cnt + 1)
    return 1
}

fn disp_queue_free(ctx: usize) {
    let ap: usize = ctx + layout.PBRT_PARSE_CTX_DISPLACEMENT_QUEUE
    let arr: usize = mem.load_usize(ap)
    ffi.lml_free(arr)
    mem.store_usize(ap, 0)
    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_N_DISPLACEMENTS, 0)
    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_CAP_DISPLACEMENTS, 0)
}

fn disp_entry_get_mesh(sc: usize, e: usize) -> usize {
    let pr: usize = mem.load_usize(e + layout.DEFERRED_DISP_PROTO)
    let mi: i32 = mem.load_i32(e + layout.DEFERRED_DISP_MESH_IDX)
    return mesh_at(sc, pr, mi)
}

fn mesh_at(sc: usize, pr: usize, mi: i32) -> usize {
    var marr: usize = 0
    if pr != 0 {
        let pm_a: usize = mem.load_usize(pr + layout.PBRT_PROTO_MESHES)
        marr = pm_a
    } else {
        let sm_a: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
        marr = sm_a
    }
    if marr != 0 {
        return marr + mi as i64 as usize * layout.PBRT_TRI_MESH_SIZE
    }
    return 0
}

// Descending Shell sort of order[0..cnt-1] by double keys[order[k]] (largest-first scheduling)
fn disp_sort_desc(order: usize, keys: usize, cnt: i32) {
    let gap0: i32 = cnt >> 1
    var gap: i32 = gap0
    while !(gap <= 0) {
        var i: i32 = gap
        while !(i >= cnt) {
            let oidx: i32 = mem.load_i32(order + i as i64 as usize * 4)
            let okey: f64 = mem.load_f64(keys + oidx as i64 as usize * 8)
            var j: i32 = i
            while j >= gap {
                let jg: i32 = j - gap
                let prev: i32 = mem.load_i32(order + jg as i64 as usize * 4)
                let pkey: f64 = mem.load_f64(keys + prev as i64 as usize * 8)
                if !(pkey < okey) {
                    break
                }
                mem.store_i32(order + j as i64 as usize * 4, prev)
                j = jg
            }
            mem.store_i32(order + j as i64 as usize * 4, oidx)
            let i1: i32 = i + 1
            i = i1
        }
        let gap_n: i32 = gap >> 1
        gap = gap_n
    }
}

// Stage 1 parallel worker: longest-edge bisection refine (largest-first via order[])
fn disp_refine_worker(start: i64, end: i64, tid: i32, job: usize) {
    let sc: usize = mem.load_usize(job + layout.DISP_JOB_CTX_SC)
    let entries: usize = mem.load_usize(job + layout.DISP_JOB_CTX_ENTRIES)
    let order: usize = mem.load_usize(job + layout.DISP_JOB_CTX_ORDER)
    let rcs: usize = mem.load_usize(job + layout.DISP_JOB_CTX_RCS)
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let n_tex: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
    var i: i64 = start
    while !(i >= end) {
        let eidx32: i32 = mem.load_i32(order + i as usize * 4)
        let eidx: i64 = eidx32 as i64
        let e: usize = entries + eidx as usize * layout.DEFERRED_DISP_SIZE
        let mp: usize = disp_entry_get_mesh(sc, e)
        let rc_slot: usize = rcs + eidx as usize * 4
        if mp != 0 {
            let dtid: i32 = mem.load_i32(e + layout.DEFERRED_DISP_DISP_TID)
            let el: f32 = mem.load_f32(e + layout.DEFERRED_DISP_EDGE_LENGTH)
            let hc: i32 = mem.load_i32(e + layout.DEFERRED_DISP_HAS_CTM)
            let ctm_arg: usize = if hc != 0 { e + layout.DEFERRED_DISP_CTM } else { 0 }
            let rc: i32 = shapes_ext.displace_mesh_refine(mp, ctm_arg, texs, n_tex, dtid, el)
            mem.store_i32(rc_slot, rc)
        } else {
            mem.store_i32(rc_slot, 2)
        }
        let i1: i64 = i + 1
        i = i1
    }
}

// Stage 3 parallel worker: per-mesh triangle face-normal accumulation (largest-first via order[])
fn disp_accum_norm_worker(start: i64, end: i64, tid: i32, job: usize) {
    let sc: usize = mem.load_usize(job + layout.DISP_JOB_CTX_SC)
    let entries: usize = mem.load_usize(job + layout.DISP_JOB_CTX_ENTRIES)
    let order: usize = mem.load_usize(job + layout.DISP_JOB_CTX_ORDER)
    let rcs: usize = mem.load_usize(job + layout.DISP_JOB_CTX_RCS)
    var i: i64 = start
    while !(i >= end) {
        let eidx32: i32 = mem.load_i32(order + i as usize * 4)
        let eidx: i64 = eidx32 as i64
        let rc: i32 = mem.load_i32(rcs + eidx as usize * 4)
        if rc == 1 {
            let mp: usize = disp_entry_get_mesh(sc, entries + eidx as usize * layout.DEFERRED_DISP_SIZE)
            if mp != 0 {
                shapes_ext.displace_mesh_accum_normals(mp)
            }
        }
        let i1: i64 = i + 1
        i = i1
    }
}

// Stage 1 (parallel across meshes, largest-first): refine + free HT
// Stage 2 (main thread -> 16-core internal parallel): texture displacement eval
// Stage 3 (parallel across meshes, largest-first by post-refine nt): triangle normal accum
// Stage 4 (main thread -> 16-core internal parallel): fused normalize(N) + CTM transform(P, N)
fn finalize_deferred_displacements(ctx: usize) {
    let job: usize = mem.stack(layout.DISP_JOB_CTX_SIZE, 8)
    let stk_ord: usize = mem.stack(1024, 4)
    let stk_rc: usize = mem.stack(1024, 4)
    let stk_est: usize = mem.stack(2048, 8)
    let arr: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_DISPLACEMENT_QUEUE)
    let cnt: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_DISPLACEMENTS)
    let no_a: bool = arr == 0
    if no_a || (cnt <= 0) {
        return
    }
    let sc: usize = mem.load_usize(ctx)
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let n_tex: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
    let c64: i64 = cnt as i64
    var ord_arr: usize = 0
    var rc_arr: usize = 0
    var est_arr: usize = 0
    var need_free: bool = false
    if cnt <= 256 {
        ord_arr = stk_ord
        rc_arr = stk_rc
        est_arr = stk_est
        need_free = false
    } else {
        let b_i32: i64 = c64 << 2
        let b_f64: i64 = c64 << 3
        let h_ord: usize = ffi.lml_alloc_zero_with_hugepage_hint(b_i32)
        let h_rc: usize = ffi.lml_alloc_zero_with_hugepage_hint(b_i32)
        let h_est: usize = ffi.lml_alloc_zero_with_hugepage_hint(b_f64)
        let o0: bool = h_ord == 0
        let o1: bool = h_rc == 0
        let o2: bool = h_est == 0
        if (o0 || o1) || o2 {
            ffi.lml_free(h_ord)
            ffi.lml_free(h_rc)
            ffi.lml_free(h_est)
            var fi: i64 = 0
            while !(fi >= c64) {
                let fe: usize = arr + fi as usize * layout.DEFERRED_DISP_SIZE
                let fmp: usize = disp_entry_get_mesh(sc, fe)
                if fmp != 0 {
                    let fdt: i32 = mem.load_i32(fe + layout.DEFERRED_DISP_DISP_TID)
                    let fel: f32 = mem.load_f32(fe + layout.DEFERRED_DISP_EDGE_LENGTH)
                    let fhc: i32 = mem.load_i32(fe + layout.DEFERRED_DISP_HAS_CTM)
                    let fctm_a: usize = if fhc != 0 { fe + layout.DEFERRED_DISP_CTM } else { 0 }
                    shapes_ext.displace_mesh(fmp, fctm_a, texs, n_tex, fdt, fel)
                }
                let fi1: i64 = fi + 1
                fi = fi1
            }
            return
        }
        ord_arr = h_ord
        rc_arr = h_rc
        est_arr = h_est
        need_free = true
    }
    let multi: bool = cnt > 1
    var k: i32 = 0
    while !(k >= cnt) {
        let k64: i64 = k as i64
        mem.store_i32(ord_arr + k64 as usize * 4, k)
        mem.store_i32(rc_arr + k64 as usize * 4, 2)
        if multi {
            let ek: usize = arr + k64 as usize * layout.DEFERRED_DISP_SIZE
            let mp_k: usize = disp_entry_get_mesh(sc, ek)
            let el_k: f32 = mem.load_f32(ek + layout.DEFERRED_DISP_EDGE_LENGTH)
            let hc_k: i32 = mem.load_i32(ek + layout.DEFERRED_DISP_HAS_CTM)
            let ctm_ka: usize = if hc_k != 0 { ek + layout.DEFERRED_DISP_CTM } else { 0 }
            let est_k: f64 = shapes_ext.displace_estimate_tris(mp_k, ctm_ka, el_k)
            mem.store_f64(est_arr + k64 as usize * 8, est_k)
        }
        let k1: i32 = k + 1
        k = k1
    }
    mem.store_usize(job + layout.DISP_JOB_CTX_SC, sc)
    mem.store_usize(job + layout.DISP_JOB_CTX_ENTRIES, arr)
    mem.store_usize(job + layout.DISP_JOB_CTX_ORDER, ord_arr)
    mem.store_usize(job + layout.DISP_JOB_CTX_RCS, rc_arr)
    if multi {
        disp_sort_desc(ord_arr, est_arr, cnt)
        var s1_k: i64 = 0
        var s1_nbig: i64 = 0
        loop {
            if s1_k >= c64 {
                s1_nbig = s1_k
                break
            }
            let s1_ei32: i32 = mem.load_i32(ord_arr + s1_k as usize * 4)
            let s1_est: f64 = mem.load_f64(est_arr + s1_ei32 as i64 as usize * 8)
            if !(s1_est >= 16384.0) {
                s1_nbig = s1_k
                break
            }
            let s1_k1: i64 = s1_k + 1
            s1_k = s1_k1
        }
        if s1_nbig > 0 {
            disp_refine_worker(0, s1_nbig, 0, job)
        }
        let s1_rem: i64 = c64 - s1_nbig
        if s1_rem > 1 {
            ffi.lml_parallel_for(s1_nbig, c64, 1, mem.function(disp_refine_worker), job)
        } else {
            if s1_rem == 1 {
                disp_refine_worker(s1_nbig, c64, 0, job)
            }
        }
    } else {
        disp_refine_worker(0, 1, 0, job)
    }
    var k2: i64 = 0
    while !(k2 >= c64) {
        var visit_s2_zero_est: bool = false
        let ei2_32: i32 = mem.load_i32(ord_arr + k2 as usize * 4)
        let ei2: i64 = ei2_32 as i64
        let rc2: i32 = mem.load_i32(rc_arr + ei2 as usize * 4)
        let ep2: usize = est_arr + ei2 as usize * 8
        if rc2 == 1 {
            let e2: usize = arr + ei2 as usize * layout.DEFERRED_DISP_SIZE
            let mp2: usize = disp_entry_get_mesh(sc, e2)
            if mp2 != 0 {
                let dt2: i32 = mem.load_i32(e2 + layout.DEFERRED_DISP_DISP_TID)
                shapes_ext.displace_mesh_eval(mp2, texs, dt2)
                let nt2: i32 = mem.load_i32(mp2 + layout.PBRT_TRI_MESH_N_TRIS)
                mem.store_f64(ep2, nt2 as f64)
            } else {
                visit_s2_zero_est = true
            }
        } else {
            visit_s2_zero_est = true
        }
        if visit_s2_zero_est {
            mem.store_f64(ep2, 0.0)
        }
        let k2_n: i64 = k2 + 1
        k2 = k2_n
    }
    if multi {
        disp_sort_desc(ord_arr, est_arr, cnt)
        var s3_k: i64 = 0
        var s3_nbig: i64 = 0
        loop {
            if s3_k >= c64 {
                s3_nbig = s3_k
                break
            }
            let s3_ei32: i32 = mem.load_i32(ord_arr + s3_k as usize * 4)
            let s3_nt: f64 = mem.load_f64(est_arr + s3_ei32 as i64 as usize * 8)
            if !(s3_nt >= 32768.0) {
                s3_nbig = s3_k
                break
            }
            let s3_k1: i64 = s3_k + 1
            s3_k = s3_k1
        }
        if s3_nbig > 0 {
            disp_accum_norm_worker(0, s3_nbig, 0, job)
        }
        let s3_rem: i64 = c64 - s3_nbig
        if s3_rem > 1 {
            ffi.lml_parallel_for(s3_nbig, c64, 1, mem.function(disp_accum_norm_worker), job)
        } else {
            if s3_rem == 1 {
                disp_accum_norm_worker(s3_nbig, c64, 0, job)
            }
        }
    } else {
        disp_accum_norm_worker(0, 1, 0, job)
    }
    var k4: i64 = 0
    while !(k4 >= c64) {
        let ei4_32: i32 = mem.load_i32(ord_arr + k4 as usize * 4)
        let ei4: i64 = ei4_32 as i64
        let e4: usize = arr + ei4 as usize * layout.DEFERRED_DISP_SIZE
        let mp4: usize = disp_entry_get_mesh(sc, e4)
        if mp4 != 0 {
            let rc4: i32 = mem.load_i32(rc_arr + ei4 as usize * 4)
            let hc4: i32 = mem.load_i32(e4 + layout.DEFERRED_DISP_HAS_CTM)
            let ctm4_a: usize = if hc4 != 0 { e4 + layout.DEFERRED_DISP_CTM } else { 0 }
            if rc4 == 1 {
                shapes_ext.displace_mesh_norm_xform(mp4, ctm4_a)
            } else {
                shapes_ext.displace_mesh_apply_ctm(mp4, ctm4_a)
            }
        }
        let k4_n: i64 = k4 + 1
        k4 = k4_n
    }
    if !need_free {
        return
    }
    ffi.lml_free(ord_arr)
    ffi.lml_free(rc_arr)
    ffi.lml_free(est_arr)
}

// Count total primitives in a PbrtProto: sum(meshes[j].n_tris) + n_shapes + n_curves
fn proto_count_prims(pr: usize) -> i64 {
    if pr == 0 {
        return 0
    }
    let meshes: usize = mem.load_usize(pr + layout.PBRT_PROTO_MESHES)
    let n_meshes: i32 = mem.load_i32(pr + layout.PBRT_PROTO_N_MESHES)
    let n_shapes: i32 = mem.load_i32(pr + layout.PBRT_PROTO_N_SHAPES)
    let n_curves: i32 = mem.load_i32(pr + layout.PBRT_PROTO_N_CURVES)
    let sh_pos: bool = n_shapes > 0
    let cv_pos: bool = n_curves > 0
    let sh_c: i32 = if sh_pos { n_shapes } else { 0 }
    let cv_c: i32 = if cv_pos { n_curves } else { 0 }
    let base: i64 = sh_c as u32 as i64 + cv_c as u32 as i64
    let has_m0: bool = meshes != 0
    if !(has_m0 && (n_meshes > 0)) {
        return base
    }
    var j: i32 = 0
    var acc: i64 = base
    while !(j >= n_meshes) {
        let nt_p: usize = (meshes + j as i64 as usize * layout.PBRT_TRI_MESH_SIZE) + layout.PBRT_TRI_MESH_N_TRIS
        let nt: i32 = mem.load_i32(nt_p)
        let acc1: i64 = acc + (if nt > 0 { nt } else { 0 }) as u32 as i64
        let j1: i32 = j + 1
        j = j1
        acc = acc1
    }
    return acc
}

// Scene finalization builds parents after the parallel leaf pass.
fn finalize_leaf_proto(proto: usize, texs: usize) {
    if mem.load_i32(proto + layout.PBRT_PROTO_N_CHILDREN) == 0 {
        scene.proto_finalize(proto, texs)
    }
}

fn finalize_proto_worker(start: i64, end: i64, tid: i32, job: usize) {
    let protos: usize = mem.load_usize(job + layout.PROTO_JOB_CTX_ENTRIES)
    let texs: usize = mem.load_usize(job + layout.PROTO_JOB_CTX_TEXTURES)
    var i: i64 = start
    while !(i >= end) {
        let pr: usize = mem.load_usize(protos + i as usize * 8)
        if pr != 0 {
            finalize_leaf_proto(pr, texs)
        }
        let i1: i64 = i + 1
        i = i1
    }
}

// internal parallel SAH BVH build & MBVH8 upgrade uses all CPU cores.
// - Small prototypes (< 32768 prims): finalize in parallel across prototypes when >= 4, else sequentially.
fn finalize_deferred_protos(ctx: usize) {
    let job: usize = mem.stack(layout.PROTO_JOB_CTX_SIZE, 8)
    let stk_small: usize = mem.stack(2048, 8)
    let sc: usize = mem.load_usize(ctx)
    let aux: usize = mem.load_usize(sc + layout.PBRT_SCENE_ACCEL_AUX)
    if aux == 0 {
        return
    }
    let protos: usize = mem.load_usize(aux + layout.PBRT_SCENE_AUX_PROTOTYPES)
    let n_protos: i32 = mem.load_i32(aux + layout.PBRT_SCENE_AUX_N_PROTOTYPES)
    let no_p: bool = protos == 0
    if no_p || (n_protos <= 0) {
        return
    }
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    var small_arr: usize = 0
    var free_sm: bool = false
    if n_protos <= 256 {
        small_arr = stk_small
        free_sm = false
    } else {
        let heap_sm: usize = ffi.lml_alloc_zero_with_hugepage_hint(n_protos as i64 << 3)
        if heap_sm == 0 {
            var ai: i32 = 0
            while !(ai >= n_protos) {
                let apr: usize = mem.load_usize(protos + ai as i64 as usize * 8)
                if apr != 0 {
                    finalize_leaf_proto(apr, texs)
                }
                let ai1: i32 = ai + 1
                ai = ai1
            }
            return
        }
        small_arr = heap_sm
        free_sm = true
    }
    var i: i32 = 0
    var n_sm: i32 = 0
    while !(i >= n_protos) {
        let pr: usize = mem.load_usize(protos + i as i64 as usize * 8)
        var n_sm_n: i32 = 0
        if pr != 0 {
            let nprim: i64 = proto_count_prims(pr)
            if nprim >= 32768 {
                finalize_leaf_proto(pr, texs)
                n_sm_n = n_sm
            } else {
                mem.store_usize(small_arr + n_sm as i64 as usize * 8, pr)
                let n_sm1: i32 = n_sm + 1
                n_sm_n = n_sm1
            }
        } else {
            n_sm_n = n_sm
        }
        let i1: i32 = i + 1
        i = i1
        n_sm = n_sm_n
    }
    if n_sm >= 4 {
        mem.store_usize(job + layout.PROTO_JOB_CTX_ENTRIES, small_arr)
        mem.store_usize(job + layout.PROTO_JOB_CTX_TEXTURES, texs)
        ffi.lml_parallel_for(0, n_sm as i64, 1, mem.function(finalize_proto_worker), job)
    } else {
        var ks: i32 = 0
        while !(ks >= n_sm) {
            let spr: usize = mem.load_usize(small_arr + ks as i64 as usize * 8)
            finalize_leaf_proto(spr, texs)
            let ks1: i32 = ks + 1
            ks = ks1
        }
    }
    if !free_sm {
        return
    }
    ffi.lml_free(small_arr)
}

fn pack_mesh_flags(ctx: usize, pl: usize, rev: i32) -> i32 {
    let ctex: usize = mem.stack(layout.PBRT_TEXTURE_SIZE, 8)
    let rev1: i32 = rev & 1
    let nt_arr: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_TEXTURES)
    let nt_cnt: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_TEXTURES)
    let tn_a: usize = lexer.pl_get_tex_name(pl, mem.literal("alpha"))
    let tid_a: i32 = name_table_find(nt_arr, nt_cnt, tn_a)
    var tid_fin: i32 = 0
    if tid_a >= 0 {
        tid_fin = tid_a
        return ((tid_fin + 1) << 1) | rev1
    }
    let p_a: usize = lexer.pl_find(pl, mem.literal("alpha"))
    if p_a == 0 {
        return rev1
    }
    let av: f32 = lexer.pl_get_float(pl, mem.literal("alpha"), 1.0 as f32)
    if !(av < 1.0 as f32) {
        return rev1
    }
    // Keep the original value. Only an exact zero is an invisible emitter.
    mem.fill(ctex, 0, layout.PBRT_TEXTURE_SIZE as i64 as usize)
    let av3: rec.Vec3f = linalg_shims.vec3_make(av, av, av)
    codec.write_vec3f(ctex + layout.PBRT_TEXTURE_VALUE, av3)
    mem.store_f32(ctex + layout.PBRT_TEXTURE_U_SCALE, 1.0 as f32)
    mem.store_f32(ctex + layout.PBRT_TEXTURE_V_SCALE, 1.0 as f32)
    let sc_a: usize = mem.load_usize(ctx)
    let tid_c: i32 = scene.scene_add_texture(sc_a, ctex)
    if !(tid_c >= 0) {
        return rev1
    }
    tid_fin = tid_c
    return ((tid_fin + 1) << 1) | rev1
}

fn add_mesh_target(ctx: usize, mesh: usize) -> i32 {
    let cp: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_PROTO)
    if cp != 0 {
        let pid: i32 = scene.proto_add_mesh(cp, mesh)
        return pid
    }
    let sc: usize = mem.load_usize(ctx)
    let sid: i32 = scene.scene_add_mesh(sc, mesh)
    return sid
}

fn add_shape_target(ctx: usize, shape: usize) -> i32 {
    let cp: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_PROTO)
    if cp != 0 {
        let pid: i32 = scene.proto_add_shape(cp, shape)
        return pid
    }
    let sc: usize = mem.load_usize(ctx)
    let sid: i32 = scene.scene_add_shape(sc, shape)
    return sid
}

fn add_curve_target(ctx: usize, curve: usize, depth: i32) -> i32 {
    let cp: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_PROTO)
    if cp != 0 {
        let pid: i32 = scene.proto_add_curve_parent(cp, curve, depth)
        return pid
    }
    let sc: usize = mem.load_usize(ctx)
    let sid: i32 = scene.scene_add_curve_parent(sc, curve, depth)
    return sid
}

fn cur_state(ctx: usize) -> usize {
    let sp: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_GRAPHICS_DEPTH)
    let st: usize = ctx + layout.PBRT_PARSE_CTX_GRAPHICS_STACK + sp as i64 as usize * layout.PBRT_GFX_STATE_SIZE
    return st
}

fn ctm_concat(ctx: usize, t: usize) {
    let tmp: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let st: usize = cur_state(ctx)
    let bits: i32 = mem.load_i32(st + layout.PBRT_GFX_STATE_ACTIVE_TRANSFORMS)
    if (bits & 1) != 0 {
        let ctm: usize = st + layout.PBRT_GFX_STATE_TRANSFORM
        animated.compose(ctm, t, tmp)
        mem.copy(ctm, tmp, layout.TRANSFORM_SIZE as i64 as usize)
    }
    if !((bits & 2) != 0) {
        return
    }
    let ctm_e: usize = st + layout.PBRT_GFX_STATE_END_TRANSFORM
    animated.compose(ctm_e, t, tmp)
    mem.copy(ctm_e, tmp, layout.TRANSFORM_SIZE as i64 as usize)
}

// Expect a quoted string token, return newly strdup'd string (or null)
// Same ASCII folding and separator removal as v4 normalizeArg. The
// argument is a private arena copy, not the lexer's input buffer.
fn normalize_option(name: usize) {
    var src: usize = name
    var dst: usize = name
    loop {
        let c: u8 = mem.load_u8(src)
        if c == 0 {
            break
        }
        let dash: bool = c == 45
        let skip: bool = dash || (c == 95)
        let upper: bool = (c - 65) < 26
        let value: u8 = if upper { c | 32 } else { c }
        mem.store_u8(dst, value)
        let src1: usize = src + 1
        let dst1: usize = if skip { dst } else { dst + 1 }
        src = src1
        dst = dst1
    }
    mem.store_u8(dst, 0)
}

fn consume_string(lex: usize) -> usize {
    let k: i32 = lexer.lex_peek(lex)
    if k != 2 {
        return 0
    }
    let s: usize = lexer.lex_str(lex)
    let dup: usize = scene.strdup(s)
    lexer.lex_consume(lex)
    return dup
}

// Expect a quoted string token, return arena-allocated string (or null)
fn consume_string_arena(lex: usize, arena: usize) -> usize {
    let k: i32 = lexer.lex_peek(lex)
    if k != 2 {
        return 0
    }
    let s: usize = lexer.lex_str(lex)
    let dup: usize = lexer.pl_arena_dup(arena, s)
    lexer.lex_consume(lex)
    return dup
}

// A failed constructor must survive concatenation, even if rounding makes
// the final matrix invertible. Preserve the missing inverse like v4 until
// Identity or Transform replaces the affected endpoint. Geometry retains
// its original fallback after WorldBegin.
fn invalid_inverse(ctx: usize, xf: usize) {
    if mem.load_i32(ctx + layout.PBRT_PARSE_CTX_IN_WORLD) == 0 {
        mem.fill(xf + layout.TRANSFORM_INVERSE, 255, layout.SQUARE_MATRIX4_SIZE)
    }
}

// Parse 16 floats inside [ ... ] into column-major -> row-major Transform
fn parse_matrix16(ctx: usize, lex: usize, out_xf: usize) {
    let a: usize = mem.stack(64, 32)
    let inverse: usize = mem.stack(64, 32)
    let k0: i32 = lexer.lex_peek(lex)
    var i: i32 = 0
    if k0 == 3 {
        lexer.lex_consume(lex)
        i = 0
    } else {
        i = 0
    }
    while !(i >= 16) {
        let v: f32 = lexer.lex_next_f32(lex)
        mem.store_f32(a + i as i64 as usize * 4, v)
        let i1: i32 = i + 1
        i = i1
    }
    let kr: i32 = lexer.lex_peek(lex)
    if kr == 4 {
        lexer.lex_consume(lex)
    }
    let ok_value: i32 = linalg_shims.mat4_invert(a, inverse)
    if ok_value == 0 {
        linalg_shims.xform_identity(out_xf)
        invalid_inverse(ctx, out_xf)
        return
    }
    linalg_shims.mat4_transpose(a, out_xf + layout.TRANSFORM_MATRIX)
    linalg_shims.mat4_transpose(inverse, out_xf + layout.TRANSFORM_INVERSE)
}

// The nonlinear conversion from reflectance to k operates on the sampled
// albedo spectrum, including when the reflectance is an RGB literal.
fn conductor_reflectance_texture(sc: usize, pl: usize, space: usize, existing: i32, grey: rec.Vec3f) -> i32 {
    if existing >= 0 {
        return existing
    }
    let tex = mem.stack(layout.PBRT_TEXTURE_SIZE, 8)
    mem.fill(tex, 0, layout.PBRT_TEXTURE_SIZE)
    let name = mem.literal("reflectance")
    codec.write_vec3f(tex + layout.PBRT_TEXTURE_VALUE, lexer.pl_get_vec3(pl, name, grey))
    mem.store_usize(tex + layout.PBRT_TEXTURE_RGB_SPACE, literal_rgb_space(pl, name, space))
    return scene.scene_add_texture(sc, tex)
}

// A per-axis literal overrides a shared texture too. Resolve its key before
// looking up either the texture or its constant fallback.
fn parse_roughness(pl: usize, table: usize, count: i32, iso: usize, u: usize, v: usize, fallback: f32, scalar: usize, axes: usize, layered: bool) -> bool {
    let up: usize = lexer.pl_find(pl, u)
    let vp: usize = lexer.pl_find(pl, v)
    let du: bool = up == 0
    let dv: bool = vp == 0
    let ku: usize = if du { iso } else { u }
    let kv: usize = if dv { iso } else { v }
    let un: usize = lexer.pl_get_tex_name(pl, ku)
    let vn: usize = lexer.pl_get_tex_name(pl, kv)
    let tu: i32 = name_table_find(table, count, un)
    let tv: i32 = name_table_find(table, count, vn)
    let ru: f32 = lexer.pl_get_float(pl, ku, fallback)
    let rv: f32 = lexer.pl_get_float(pl, kv, fallback)
    mem.store_f32(scalar, ru)
    let a: rec.I32I32F32Result = rec.I32I32F32Result { a: tu, b: 0, c: 0.0 }
    let b: rec.I32I32F32Result = vec.with_i32_i32_f32_result_1(a, tv)
    let c: rec.I32I32F32Result = vec.with_i32_i32_f32_result_2(b, rv)
    codec.write_i32_i32_f32_result(axes, c)
    let has_u: bool = tu >= 0
    let textured: bool = has_u || (tv >= 0)
    return textured || (layered && !(ru == rv))
}

// Layer 0 holds the IDs and fallback values of the two bare-surface
// roughness axes. A nonzero flag defers evaluation until a hit is known.
fn parse_surface_roughness(pl: usize, nt_arr: usize, nt_cnt: i32, mat: usize) {
    let f7 = mat + layout.PBRT_MATERIAL_ROUGHNESS_U
    let f8 = mat + layout.PBRT_MATERIAL_ROUGHNESS_V
    let c_diff: bool = parse_roughness(pl, nt_arr, nt_cnt, mem.literal("roughness"), mem.literal("uroughness"), mem.literal("vroughness"), 0.0 as f32, f7, mat + layout.PBRT_MATERIAL_LAYER_PARAMS, false)
    let c_rv: f32 = mem.load_f32(mat + layout.PBRT_MATERIAL_LAYER_PARAMS + 8)
    mem.store_f32(f8, c_rv)
    mem.store_i32(mat + layout.PBRT_MATERIAL_LAYER_FLAGS, c_diff as i32)
}

// Direct spectra and composite texture inputs use the same evaluation
// path as named constant textures.
fn spectrum_texture(sc: usize, pl: usize, name: usize, fallback: i32) -> i32 {
    let curve = new_spectrum_curve(lexer.pl_find(pl, name), 0, 0)
    if curve == 0 {
        return fallback
    }
    let tex = mem.stack(layout.PBRT_TEXTURE_SIZE, 8)
    mem.fill(tex, 0, layout.PBRT_TEXTURE_SIZE)
    mem.store_i32(tex + layout.PBRT_TEXTURE_KIND, 13)
    mem.store_usize(tex + layout.PBRT_TEXTURE_EXTRA, curve)
    let rgb = lexer.pl_get_vec3(pl, name, rec.zero_vec3f())
    codec.write_vec3f(tex + layout.PBRT_TEXTURE_VALUE, rgb)
    let id = scene.scene_add_texture(sc, tex)
    if id < 0 {
        ffi.lml_free(curve)
        return fallback
    }
    return id
}

fn build_material(ctx: usize, type_str: usize, pl: usize) -> i32 {
    let mat: usize = mem.stack(layout.PBRT_MATERIAL_SIZE, 8)
    let nm_tex: usize = mem.stack(layout.PBRT_TEXTURE_SIZE, 8)
    let sss_sa: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let sss_ss: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let sc: usize = mem.load_usize(ctx)
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE as i64 as usize)
    let rgb_state: usize = cur_state(ctx)
    let rgb_cs: usize = mem.load_usize(rgb_state + layout.PBRT_GFX_STATE_RGB_SPACE)
    let rgb0_slot: usize = mat + layout.PBRT_MATERIAL_RGB_SPACES
    let rgb1_slot: usize = mat + layout.PBRT_MATERIAL_RGB_SPACES + 8
    let rgb2_slot: usize = mat + layout.PBRT_MATERIAL_RGB_SPACES + 16
    let f0: usize = mat + layout.PBRT_MATERIAL_KIND
    let f1: usize = mat + layout.PBRT_MATERIAL_TEXTURE0
    let f2: usize = mat + layout.PBRT_MATERIAL_TEXTURE1
    let f3: usize = mat + layout.PBRT_MATERIAL_TEXTURE2
    let f4: usize = mat + layout.PBRT_MATERIAL_RGB0
    let f5: usize = mat + layout.PBRT_MATERIAL_RGB1
    let f6: usize = mat + layout.PBRT_MATERIAL_RGB2
    let f7: usize = mat + layout.PBRT_MATERIAL_ROUGHNESS_U
    let f8: usize = mat + layout.PBRT_MATERIAL_ROUGHNESS_V
    let f9: usize = mat + layout.PBRT_MATERIAL_ETA
    let f10: usize = mat + layout.PBRT_MATERIAL_PARAM0
    let f11: usize = mat + layout.PBRT_MATERIAL_PARAM1
    mem.store_i32(f1, -1)
    mem.store_i32(f2, -1)
    mem.store_i32(f3, -1)
    let grey: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 0.5 as f32)
    let blk: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    codec.write_vec3f(f4, grey)
    codec.write_vec3f(f5, blk)
    codec.write_vec3f(f6, blk)
    mem.store_f32(f9, 1.5 as f32)
    let remap: i32 = lexer.pl_get_int(pl, mem.literal("remaproughness"), 1)
    mem.store_i32(mat + layout.PBRT_MATERIAL_REMAP_ROUGHNESS, remap)
    let nt_arr: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_TEXTURES)
    let nt_cnt: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_TEXTURES)
    let tname_r: usize = lexer.pl_get_tex_name(pl, mem.literal("reflectance"))
    let named_tid_r = name_table_find(nt_arr, nt_cnt, tname_r)
    let tid_r = spectrum_texture(sc, pl, mem.literal("reflectance"), named_tid_r)
    mem.store_i32(f1, tid_r)
    let f17: usize = mat + layout.PBRT_MATERIAL_BAKED_FLAGS
    let tname_d: usize = lexer.pl_get_tex_name(pl, mem.literal("displacement"))
    let tid_d: i32 = name_table_find(nt_arr, nt_cnt, tname_d)
    let has_disp: bool = tid_d >= 0
    let disp_bits: i32 = if has_disp { ((tid_d + 1) & 16383) << 4 } else { 0 }
    let nm_fn: usize = lexer.pl_get_str(pl, mem.literal("normalmap"), 0)
    var nm_bits: i32 = 0
    if nm_fn != 0 {
        let nm_c0: u8 = mem.load_u8(nm_fn)
        if nm_c0 != 0 {
            let nm_cd: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
            let nm_full: usize = resolve_input(nm_cd, nm_fn)
            if nm_full != 0 {
                var visit_nm_mk_tex: bool = false
                let nm_cached: usize = mip_cache_find(ctx, nm_full, 2, 1, 8.0 as f32, 3, 0.0 as f32)
                var nm_mm_fin: usize = 0
                var nm_is_sh: i32 = 0
                if nm_cached != 0 {
                    ffi.lml_free(nm_full)
                    nm_mm_fin = nm_cached
                    nm_is_sh = 1
                    visit_nm_mk_tex = true
                } else {
                    let nm_mm_new: usize = ffi.lml_alloc_zero(layout.PBRT_MIP_MAP_SIZE as i64)
                    if nm_mm_new == 0 {
                        ffi.lml_free(nm_full)
                        nm_bits = 0
                    } else {
                        let nm_put_ok: i32 = mip_cache_put(ctx, nm_full, 2, 1, 8.0 as f32, nm_mm_new, 3, 0.0 as f32)
                        ffi.lml_free(nm_full)
                        if nm_put_ok != 0 {
                            nm_mm_fin = nm_mm_new
                            nm_is_sh = 0
                            visit_nm_mk_tex = true
                        } else {
                            ffi.lml_free(nm_mm_new)
                            nm_bits = 0
                        }
                    }
                }
                if visit_nm_mk_tex {
                    mem.fill(nm_tex, 0, layout.PBRT_TEXTURE_SIZE as i64 as usize)
                    mem.store_i32(nm_tex + layout.PBRT_TEXTURE_KIND, 1)
                    mem.store_i32(nm_tex + layout.PBRT_TEXTURE_FLAGS, nm_is_sh)
                    let nm_def: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 1.0 as f32)
                    codec.write_vec3f(nm_tex + layout.PBRT_TEXTURE_VALUE, nm_def)
                    mem.store_f32(nm_tex + layout.PBRT_TEXTURE_U_SCALE, 1.0 as f32)
                    mem.store_f32(nm_tex + layout.PBRT_TEXTURE_V_SCALE, 1.0 as f32)
                    mem.store_usize(nm_tex + layout.PBRT_TEXTURE_MIP_MAP, nm_mm_fin)
                    let tid_nm: i32 = scene.scene_add_texture(sc, nm_tex)
                    let has_nm: bool = tid_nm >= 0
                    let nm_bits_ok: i32 = if has_nm { ((tid_nm + 1) & 16383) << 18 } else { 0 }
                    nm_bits = nm_bits_ok
                }
            } else {
                nm_bits = 0
            }
        } else {
            nm_bits = 0
        }
    } else {
        nm_bits = 0
    }
    var visit_m_diff: bool = false
    mem.store_i32(f17, disp_bits | nm_bits)
    let is_diff: i32 = ffi.lml_str_eq(type_str, mem.literal("diffuse"))
    if is_diff != 0 {
        visit_m_diff = true
    } else {
        let is_c: i32 = ffi.lml_str_eq(type_str, mem.literal("conductor"))
        if is_c != 0 {
            mem.store_i32(f0, 1)
            let fb_ce: rec.Vec3f = linalg_shims.vec3_make(0.2 as f32, 0.9 as f32, 1.5 as f32)
            let fb_ck: rec.Vec3f = linalg_shims.vec3_make(3.1 as f32, 2.4 as f32, 1.9 as f32)
            let def_ce: rec.Vec3f = parser_named_spec_rgb(mem.literal("metal-Cu-eta"), fb_ce)
            let def_ck: rec.Vec3f = parser_named_spec_rgb(mem.literal("metal-Cu-k"), fb_ck)
            let c_p_eta: usize = lexer.pl_find(pl, mem.literal("eta"))
            let c_p_k: usize = lexer.pl_find(pl, mem.literal("k"))
            let c_p_ref: usize = lexer.pl_find(pl, mem.literal("reflectance"))
            let c_no_ek0: bool = c_p_eta == 0
            let c_no_ek: bool = c_no_ek0 && (c_p_k == 0)
            var ce: rec.Vec3f = rec.zero_vec3f()
            var ck: rec.Vec3f = rec.zero_vec3f()
            if c_no_ek && (c_p_ref != 0) {
                let reflection = conductor_reflectance_texture(sc, pl, rgb_cs, tid_r, grey)
                mem.store_i32(f1, reflection)
                ce = linalg_shims.vec3_make(1.0, 1.0, 1.0)
            } else {
                let curve_eta: i32 = conductor_curve(ctx, c_p_eta, mem.literal("metal-Cu-eta"), mat, 0)
                let curve_k: i32 = conductor_curve(ctx, c_p_k, mem.literal("metal-Cu-k"), mat, 1)
                mem.store_i32(f2, curve_eta)
                mem.store_i32(f3, curve_k)
                mem.store_i32(f1, -1)
                let ce_ek: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("eta"), def_ce)
                let ce_ek_cs: usize = literal_rgb_space(pl, mem.literal("eta"), rgb_cs)
                mem.store_usize(rgb0_slot, ce_ek_cs)
                let ck_ek: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("k"), def_ck)
                let ck_ek_cs: usize = literal_rgb_space(pl, mem.literal("k"), rgb_cs)
                mem.store_usize(rgb1_slot, ck_ek_cs)
                ce = ce_ek
                ck = ck_ek
            }
            codec.write_vec3f(f4, ce)
            codec.write_vec3f(f5, ck)
            parse_surface_roughness(pl, nt_arr, nt_cnt, mat)
        } else {
            let is_e: i32 = ffi.lml_str_eq(type_str, mem.literal("dielectric"))
            if is_e != 0 {
                mem.store_i32(f0, 2)
                let eta_e: f32 = lexer.pl_get_float(pl, mem.literal("eta"), 1.5 as f32)
                parse_surface_roughness(pl, nt_arr, nt_cnt, mat)
                mem.store_f32(f9, eta_e)
                parser_pack_spectral_eta(pl, mem.literal("eta"), mat)
            } else {
                let is_dt: i32 = ffi.lml_str_eq(type_str, mem.literal("diffusetransmission"))
                if is_dt != 0 {
                    mem.store_i32(f0, 3)
                    let tname_dt: usize = lexer.pl_get_tex_name(pl, mem.literal("transmittance"))
                    let named_tid_dt = name_table_find(nt_arr, nt_cnt, tname_dt)
                    let tid_dt = spectrum_texture(sc, pl, mem.literal("transmittance"), named_tid_dt)
                    mem.store_i32(f2, tid_dt)
                    let qgrey: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.25 as f32, 0.25 as f32)
                    let dt_r: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("reflectance"), qgrey)
                    let dt_r_cs: usize = literal_rgb_space(pl, mem.literal("reflectance"), rgb_cs)
                    mem.store_usize(rgb0_slot, dt_r_cs)
                    let dt_t: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("transmittance"), qgrey)
                    let dt_t_cs: usize = literal_rgb_space(pl, mem.literal("transmittance"), rgb_cs)
                    mem.store_usize(rgb1_slot, dt_t_cs)
                    let dt_sc: f32 = lexer.pl_get_float(pl, mem.literal("scale"), 1.0 as f32)
                    mem.store_i32(f3, 1)
                    codec.write_vec3f(f4, dt_r)
                    codec.write_vec3f(f5, dt_t)
                    mem.store_f32(f10, dt_sc)
                } else {
                    var visit_coating: bool = false
                    let is_cd: i32 = ffi.lml_str_eq(type_str, mem.literal("coateddiffuse"))
                    var layer_axes: i32 = 0
                    if is_cd != 0 {
                        mem.store_i32(f0, 4)
                        let cd_r: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("reflectance"), grey)
                        let cd_r_cs: usize = literal_rgb_space(pl, mem.literal("reflectance"), rgb_cs)
                        mem.store_usize(rgb0_slot, cd_r_cs)
                        attach_material_curve(ctx, mat, lexer.pl_find(pl, mem.literal("albedo")), 3)
                        let cd_a: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("albedo"), blk)
                        let cd_a_cs: usize = literal_rgb_space(pl, mem.literal("albedo"), rgb_cs)
                        mem.store_usize(rgb2_slot, cd_a_cs)
                        codec.write_vec3f(f4, cd_r)
                        codec.write_vec3f(f6, cd_a)
                        let tn_cdr0: usize = lexer.pl_get_tex_name(pl, mem.literal("roughness"))
                        let tid_cdr0: i32 = name_table_find(nt_arr, nt_cnt, tn_cdr0)
                        let tn_cdr1: usize = lexer.pl_get_tex_name(pl, mem.literal("interface.roughness"))
                        let tid_cdr1: i32 = name_table_find(nt_arr, nt_cnt, tn_cdr1)
                        let tid_cdr: i32 = if tid_cdr1 >= 0 { tid_cdr1 } else { tid_cdr0 }
                        let tn_cdru: usize = lexer.pl_get_tex_name(pl, mem.literal("uroughness"))
                        let tid_cdru0: i32 = name_table_find(nt_arr, nt_cnt, tn_cdru)
                        let tid_cdru: i32 = if tid_cdru0 >= 0 { tid_cdru0 } else { tid_cdr }
                        let tn_cdrv: usize = lexer.pl_get_tex_name(pl, mem.literal("vroughness"))
                        let tid_cdrv0: i32 = name_table_find(nt_arr, nt_cnt, tn_cdrv)
                        let tid_cdrv: i32 = if tid_cdrv0 >= 0 { tid_cdrv0 } else { tid_cdr }
                        mem.store_i32(f2, tid_cdru)
                        mem.store_i32(f3, tid_cdrv)
                        let rcd0: f32 = lexer.pl_get_float(pl, mem.literal("roughness"), 0.0 as f32)
                        let rcd1: f32 = lexer.pl_get_float(pl, mem.literal("interface.roughness"), rcd0)
                        let rcdu: f32 = lexer.pl_get_float(pl, mem.literal("uroughness"), rcd1)
                        let rcdv: f32 = lexer.pl_get_float(pl, mem.literal("vroughness"), rcd1)
                        let ecd0: f32 = lexer.pl_get_float(pl, mem.literal("eta"), 1.5 as f32)
                        let ecd1: f32 = lexer.pl_get_float(pl, mem.literal("interface.eta"), ecd0)
                        let th_cd: f32 = lexer.pl_get_float(pl, mem.literal("thickness"), 0.01 as f32)
                        mem.store_f32(f7, rcdu)
                        mem.store_f32(f8, rcdv)
                        mem.store_f32(f9, ecd1)
                        mem.store_f32(f10, th_cd)
                        parser_pack_spectral_eta(pl, mem.literal("eta"), mat)
                        parser_pack_spectral_eta(pl, mem.literal("interface.eta"), mat)
                        layer_axes = 0
                        visit_coating = true
                    } else {
                        let is_cc: i32 = ffi.lml_str_eq(type_str, mem.literal("coatedconductor"))
                        if is_cc != 0 {
                            mem.store_i32(f0, 5)
                            let fb_cce: rec.Vec3f = linalg_shims.vec3_make(0.2 as f32, 0.9 as f32, 1.5 as f32)
                            let fb_cck: rec.Vec3f = linalg_shims.vec3_make(3.1 as f32, 2.4 as f32, 1.9 as f32)
                            let def_cce: rec.Vec3f = parser_named_spec_rgb(mem.literal("metal-Cu-eta"), fb_cce)
                            let def_cck: rec.Vec3f = parser_named_spec_rgb(mem.literal("metal-Cu-k"), fb_cck)
                            let cc_pe0: usize = lexer.pl_find(pl, mem.literal("eta"))
                            let cc_pe1: usize = lexer.pl_find(pl, mem.literal("conductor.eta"))
                            let cc_pk0: usize = lexer.pl_find(pl, mem.literal("k"))
                            let cc_pk1: usize = lexer.pl_find(pl, mem.literal("conductor.k"))
                            let cc_pr: usize = lexer.pl_find(pl, mem.literal("reflectance"))
                            let cc_ne0: bool = cc_pe0 == 0
                            let cc_ne1: bool = cc_pe1 == 0
                            let cc_nk0: bool = cc_pk0 == 0
                            let cc_nk1: bool = cc_pk1 == 0
                            let cc_ne: bool = cc_ne0 && cc_ne1
                            let cc_no_ek: bool = cc_ne && (cc_nk0 && cc_nk1)
                            var cce: rec.Vec3f = rec.zero_vec3f()
                            var cck: rec.Vec3f = rec.zero_vec3f()
                            if cc_no_ek && (cc_pr != 0) {
                                let reflection = conductor_reflectance_texture(sc, pl, rgb_cs, tid_r, grey)
                                mem.store_i32(f1, reflection)
                                cce = linalg_shims.vec3_make(1.0, 1.0, 1.0)
                            } else {
                                let cc_pe: usize = if cc_ne1 { cc_pe0 } else { cc_pe1 }
                                let cc_pk: usize = if cc_nk1 { cc_pk0 } else { cc_pk1 }
                                let cc_curve_eta: i32 = conductor_curve(ctx, cc_pe, mem.literal("metal-Cu-eta"), mat, 0)
                                let cc_curve_k: i32 = conductor_curve(ctx, cc_pk, mem.literal("metal-Cu-k"), mat, 1)
                                mem.store_i32(f2, cc_curve_eta)
                                mem.store_i32(f3, cc_curve_k)
                                mem.store_i32(f1, -1)
                                let cce0: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("eta"), def_cce)
                                let cce_e: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("conductor.eta"), cce0)
                                let cce_e_key: usize = if cc_ne1 { mem.literal("eta") } else { mem.literal("conductor.eta") }
                                let cce_e_cs: usize = literal_rgb_space(pl, cce_e_key, rgb_cs)
                                mem.store_usize(rgb0_slot, cce_e_cs)
                                let cck0: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("k"), def_cck)
                                let cck_e: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("conductor.k"), cck0)
                                let cck_e_key: usize = if cc_nk1 { mem.literal("k") } else { mem.literal("conductor.k") }
                                let cck_e_cs: usize = literal_rgb_space(pl, cck_e_key, rgb_cs)
                                mem.store_usize(rgb1_slot, cck_e_cs)
                                cce = cce_e
                                cck = cck_e
                            }
                            attach_material_curve(ctx, mat, lexer.pl_find(pl, mem.literal("albedo")), 3)
                            let cca: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("albedo"), blk)
                            let cca_cs: usize = literal_rgb_space(pl, mem.literal("albedo"), rgb_cs)
                            mem.store_usize(rgb2_slot, cca_cs)
                            codec.write_vec3f(f4, cce)
                            codec.write_vec3f(f5, cck)
                            codec.write_vec3f(f6, cca)
                            let r_top0: f32 = lexer.pl_get_float(pl, mem.literal("roughness"), 0.0 as f32)
                            let if_axes: bool = parse_roughness(pl, nt_arr, nt_cnt, mem.literal("interface.roughness"), mem.literal("interface.uroughness"), mem.literal("interface.vroughness"), r_top0, f7, mat + layout.PBRT_MATERIAL_LAYER_PARAMS, true)
                            let cd_axes: bool = parse_roughness(pl, nt_arr, nt_cnt, mem.literal("conductor.roughness"), mem.literal("conductor.uroughness"), mem.literal("conductor.vroughness"), 0.0 as f32, f8, mat + layout.PBRT_MATERIAL_LAYER_PARAMS + 12, true)
                            let axes_flag: i32 = (if_axes || cd_axes) as i32
                            let ecc: f32 = lexer.pl_get_float(pl, mem.literal("interface.eta"), 1.5 as f32)
                            let th_cc: f32 = lexer.pl_get_float(pl, mem.literal("thickness"), 0.01 as f32)
                            mem.store_f32(f9, ecc)
                            mem.store_f32(f10, th_cc)
                            parser_pack_spectral_eta(pl, mem.literal("interface.eta"), mat)
                            layer_axes = axes_flag
                            visit_coating = true
                        } else {
                            var visit_m_if: bool = false
                            if type_str == 0 {
                                visit_m_if = true
                            } else {
                                let if_c0: u8 = mem.load_u8(type_str)
                                if if_c0 == 0 {
                                    visit_m_if = true
                                } else {
                                    let is_if: i32 = ffi.lml_str_eq(type_str, mem.literal("interface"))
                                    let is_none: i32 = ffi.lml_str_eq(type_str, mem.literal("none"))
                                    let bif0: bool = is_if != 0
                                    if bif0 || (is_none != 0) {
                                        visit_m_if = true
                                    } else {
                                        let is_h: i32 = ffi.lml_str_eq(type_str, mem.literal("hair"))
                                        if is_h != 0 {
                                            mem.store_i32(f0, 7)
                                            let bm: f32 = lexer.pl_get_float(pl, mem.literal("beta_m"), 0.3 as f32)
                                            let bn: f32 = lexer.pl_get_float(pl, mem.literal("beta_n"), 0.3 as f32)
                                            let alp: f32 = lexer.pl_get_float(pl, mem.literal("alpha"), 2.0 as f32)
                                            let eh: f32 = lexer.pl_get_float(pl, mem.literal("eta"), 1.55 as f32)
                                            mem.store_f32(f7, bm)
                                            mem.store_f32(f8, bn)
                                            mem.store_f32(f9, eh)
                                            let h_p_sa: usize = lexer.pl_find(pl, mem.literal("sigma_a"))
                                            if h_p_sa != 0 {
                                                attach_material_curve(ctx, mat, h_p_sa, 1)
                                                let h_sa: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("sigma_a"), blk)
                                                let h_sa_cs: usize = literal_rgb_space(pl, mem.literal("sigma_a"), rgb_cs)
                                                mem.store_usize(rgb1_slot, h_sa_cs)
                                                codec.write_vec3f(f5, h_sa)
                                                mem.store_i32(f1, 1)
                                                let hp_sa: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, alp)
                                                codec.write_vec3f(f4, hp_sa)
                                            } else {
                                                let h_p_ref: usize = lexer.pl_find(pl, mem.literal("reflectance"))
                                                let h_p_col: usize = lexer.pl_find(pl, mem.literal("color"))
                                                let h_has_ref: bool = h_p_ref != 0
                                                if h_has_ref || (h_p_col != 0) {
                                                    let h_col_k: usize = if h_has_ref { mem.literal("reflectance") } else { mem.literal("color") }
                                                    attach_material_curve(ctx, mat, lexer.pl_find(pl, h_col_k), 1)
                                                    let h_col: rec.Vec3f = lexer.pl_get_vec3(pl, h_col_k, grey)
                                                    let h_col_cs: usize = literal_rgb_space(pl, h_col_k, rgb_cs)
                                                    mem.store_usize(rgb1_slot, h_col_cs)
                                                    codec.write_vec3f(f5, h_col)
                                                    mem.store_i32(f1, 2)
                                                    let hp_col: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, alp)
                                                    codec.write_vec3f(f4, hp_col)
                                                } else {
                                                    let h_p_eum: usize = lexer.pl_find(pl, mem.literal("eumelanin"))
                                                    let h_p_phe: usize = lexer.pl_find(pl, mem.literal("pheomelanin"))
                                                    let h_no_eum: bool = h_p_eum == 0
                                                    let h_eum_def: f32 = if h_no_eum && (h_p_phe != 0) { 0.0 as f32 } else { 1.3 as f32 }
                                                    let eum: f32 = lexer.pl_get_float(pl, mem.literal("eumelanin"), h_eum_def)
                                                    let phe: f32 = lexer.pl_get_float(pl, mem.literal("pheomelanin"), 0.0 as f32)
                                                    let hp: rec.Vec3f = linalg_shims.vec3_make(eum, phe, alp)
                                                    codec.write_vec3f(f4, hp)
                                                    mem.store_i32(f1, 0)
                                                }
                                            }
                                        } else {
                                            let is_td: i32 = ffi.lml_str_eq(type_str, mem.literal("thindielectric"))
                                            if is_td != 0 {
                                                mem.store_i32(f0, 8)
                                                let etd: f32 = lexer.pl_get_float(pl, mem.literal("eta"), 1.5 as f32)
                                                mem.store_f32(f9, etd)
                                                parser_pack_spectral_eta(pl, mem.literal("eta"), mat)
                                            } else {
                                                let is_mx: i32 = ffi.lml_str_eq(type_str, mem.literal("mix"))
                                                if is_mx != 0 {
                                                    mem.store_i32(f0, 9)
                                                    let m1_a: usize = lexer.pl_get_str(pl, mem.literal("materials"), 0)
                                                    let m2_a: usize = lexer.pl_get_str2(pl, mem.literal("materials"))
                                                    var m1_s: usize = 0
                                                    if m1_a == 0 {
                                                        let m1_b: usize = lexer.pl_get_str(pl, mem.literal("namedmaterial1"), 0)
                                                        m1_s = m1_b
                                                    } else {
                                                        m1_s = m1_a
                                                    }
                                                    var m2_s: usize = 0
                                                    if m2_a == 0 {
                                                        let m2_b: usize = lexer.pl_get_str(pl, mem.literal("namedmaterial2"), 0)
                                                        m2_s = m2_b
                                                    } else {
                                                        m2_s = m2_a
                                                    }
                                                    let nm_arr: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_MATERIALS)
                                                    let nm_cnt: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_MATERIALS)
                                                    // Mix materials can reuse their otherwise unused baked color slots.
                                                    if m1_s != 0 && m2_s != 0 {
                                                        let h1 = ffi.lml_murmur_hash64a(m1_s, ffi.lml_str_len(m1_s) as i64, 0)
                                                        let h2 = ffi.lml_murmur_hash64a(m2_s, ffi.lml_str_len(m2_s) as i64, 0)
                                                        mem.store_i64(mat + layout.PBRT_MATERIAL_BAKED0, h1)
                                                        mem.store_i64(mat + layout.PBRT_MATERIAL_BAKED0 + 8, h2)
                                                        mem.store_i32(mat + layout.PBRT_MATERIAL_BAKED1, 1)
                                                    }
                                                    let mid1: i32 = name_table_find(nm_arr, nm_cnt, m1_s)
                                                    let mid2: i32 = name_table_find(nm_arr, nm_cnt, m2_s)
                                                    mem.store_i32(f1, mid1)
                                                    mem.store_i32(f2, mid2)
                                                    let tn_amt: usize = lexer.pl_get_tex_name(pl, mem.literal("amount"))
                                                    let tid_amt: i32 = name_table_find(nt_arr, nt_cnt, tn_amt)
                                                    mem.store_i32(f3, tid_amt)
                                                    let amt_f: f32 = lexer.pl_get_float(pl, mem.literal("amount"), 0.5 as f32)
                                                    mem.store_f32(f7, amt_f)
                                                } else {
                                                    let is_ss: i32 = ffi.lml_str_eq(type_str, mem.literal("subsurface"))
                                                    if is_ss != 0 {
                                                        mem.store_i32(f0, 10)
                                                        let sss_sc: f32 = lexer.pl_get_float(pl, mem.literal("scale"), 1.0 as f32)
                                                        let g_s0: f32 = lexer.pl_get_float(pl, mem.literal("g"), 0.0 as f32)
                                                        let sss_def_sa: rec.Vec3f = linalg_shims.vec3_make(0.0011 as f32, 0.0024 as f32, 0.014 as f32)
                                                        let sss_def_ss: rec.Vec3f = linalg_shims.vec3_make(2.55 as f32, 3.21 as f32, 3.77 as f32)
                                                        let sss_nm: usize = lexer.pl_get_str(pl, mem.literal("name"), 0)
                                                        let sss_ok: i32 = bssrdf.measured_sss_preset(sss_nm, sss_sa, sss_ss)
                                                        var sss_mode: i32 = 0
                                                        var f4_sss: rec.Vec3f = rec.zero_vec3f()
                                                        var f5_sss: rec.Vec3f = rec.zero_vec3f()
                                                        var g_s: f32 = 0.0
                                                        if sss_ok != 0 {
                                                            let sa_pre0: rec.Vec3f = codec.read_vec3f(sss_sa)
                                                            let ss_pre0: rec.Vec3f = codec.read_vec3f(sss_ss)
                                                            sss_mode = 0
                                                            f4_sss = sa_pre0
                                                            f5_sss = ss_pre0
                                                            g_s = 0.0 as f32
                                                        } else {
                                                            let p_sa: usize = lexer.pl_find(pl, mem.literal("sigma_a"))
                                                            let p_ss: usize = lexer.pl_find(pl, mem.literal("sigma_s"))
                                                            let has_sa: bool = p_sa != 0
                                                            if has_sa || (p_ss != 0) {
                                                                attach_material_curve(ctx, mat, p_sa, 0)
                                                                let sa_pl0: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("sigma_a"), sss_def_sa)
                                                                let sa_pl0_cs: usize = literal_rgb_space(pl, mem.literal("sigma_a"), rgb_cs)
                                                                mem.store_usize(rgb0_slot, sa_pl0_cs)
                                                                attach_material_curve(ctx, mat, p_ss, 1)
                                                                let ss_pl0: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("sigma_s"), sss_def_ss)
                                                                let ss_pl0_cs: usize = literal_rgb_space(pl, mem.literal("sigma_s"), rgb_cs)
                                                                mem.store_usize(rgb1_slot, ss_pl0_cs)
                                                                sss_mode = 0
                                                                f4_sss = sa_pl0
                                                                f5_sss = ss_pl0
                                                                g_s = g_s0
                                                            } else {
                                                                let has_rt: bool = tid_r >= 0
                                                                let p_rf: usize = lexer.pl_find(pl, mem.literal("reflectance"))
                                                                if has_rt || (p_rf != 0) {
                                                                    let rf_pl: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("reflectance"), grey)
                                                                    let rf_pl_cs: usize = literal_rgb_space(pl, mem.literal("reflectance"), rgb_cs)
                                                                    mem.store_usize(rgb0_slot, rf_pl_cs)
                                                                    let sss_one: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
                                                                    attach_material_curve(ctx, mat, lexer.pl_find(pl, mem.literal("mfp")), 1)
                                                                    let mfp_pl0: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("mfp"), sss_one)
                                                                    let mfp_pl0_cs: usize = literal_rgb_space(pl, mem.literal("mfp"), rgb_cs)
                                                                    mem.store_usize(rgb1_slot, mfp_pl0_cs)
                                                                    sss_mode = 1
                                                                    f4_sss = rf_pl
                                                                    f5_sss = mfp_pl0
                                                                    g_s = g_s0
                                                                } else {
                                                                    sss_mode = 0
                                                                    f4_sss = sss_def_sa
                                                                    f5_sss = sss_def_ss
                                                                    g_s = g_s0
                                                                }
                                                            }
                                                        }
                                                        // Scale the evaluated spectra, preserving the RGB inputs to the color transforms.
                                                        mem.store_f32(f10, sss_sc)
                                                        mem.store_i32(f3, sss_mode)
                                                        codec.write_vec3f(f4, f4_sss)
                                                        codec.write_vec3f(f5, f5_sss)
                                                        let rs0: f32 = lexer.pl_get_float(pl, mem.literal("roughness"), 0.0 as f32)
                                                        let rsu: f32 = lexer.pl_get_float(pl, mem.literal("uroughness"), rs0)
                                                        let rsv: f32 = lexer.pl_get_float(pl, mem.literal("vroughness"), rs0)
                                                        let eta_s: f32 = lexer.pl_get_float(pl, mem.literal("eta"), 1.33 as f32)
                                                        mem.store_f32(f7, rsu)
                                                        mem.store_f32(f8, rsv)
                                                        mem.store_f32(f9, eta_s)
                                                        mem.store_f32(f11, g_s)
                                                        parser_pack_spectral_eta(pl, mem.literal("eta"), mat)
                                                    } else {
                                                        let is_ms: i32 = ffi.lml_str_eq(type_str, mem.literal("measured"))
                                                        if is_ms != 0 {
                                                            mem.store_i32(f0, 11)
                                                            let ms_fn: usize = lexer.pl_get_str(pl, mem.literal("filename"), 0)
                                                            var ms_id: i32 = 0
                                                            if ms_fn != 0 {
                                                                let ms_cd: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
                                                                let ms_full: usize = resolve_input(ms_cd, ms_fn)
                                                                let ms_id0: i32 = bssrdf.measured_bsdf_load(ms_full)
                                                                ffi.lml_free(ms_full)
                                                                ms_id = ms_id0
                                                            } else {
                                                                let ms_id1: i32 = bssrdf.measured_bsdf_load(0)
                                                                ms_id = ms_id1
                                                            }
                                                            mem.store_i32(f1, ms_id)
                                                        } else {
                                                            visit_m_diff = true
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            if visit_m_if {
                                mem.store_i32(f0, 6)
                            }
                        }
                    }
                    if visit_coating {
                        let layer_seed: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_DEFAULT_SEED)
                        let layer_n: i32 = lexer.pl_get_int(pl, mem.literal("nsamples"), 1)
                        let layer_depth: i32 = lexer.pl_get_int(pl, mem.literal("maxdepth"), 10)
                        let layer_g: f32 = lexer.pl_get_float(pl, mem.literal("g"), 0.0 as f32)
                        let layer_gt: usize = lexer.pl_get_tex_name(pl, mem.literal("g"))
                        let layer_tt: usize = lexer.pl_get_tex_name(pl, mem.literal("thickness"))
                        let layer_g_id: i32 = name_table_find(nt_arr, nt_cnt, layer_gt)
                        let layer_t_id: i32 = name_table_find(nt_arr, nt_cnt, layer_tt)
                        mem.store_f32(f11, layer_g)
                        mem.store_i32(mat + layout.PBRT_MATERIAL_SEED, layer_seed)
                        mem.store_i32(mat + layout.PBRT_MATERIAL_SAMPLE_COUNT, layer_n)
                        mem.store_i32(mat + layout.PBRT_MATERIAL_MAX_DEPTH, layer_depth)
                        mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE3, layer_t_id)
                        mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE4, layer_g_id)
                        let has_gt: bool = layer_g_id >= 0
                        let layer_flags: i32 = layer_axes | (if has_gt || (layer_t_id >= 0) { 2 } else { 0 })
                        mem.store_i32(mat + layout.PBRT_MATERIAL_LAYER_FLAGS, layer_flags)
                    }
                }
            }
        }
    }
    if visit_m_diff {
        mem.store_i32(f0, 0)
        let r_d: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("reflectance"), grey)
        let r_d_cs: usize = literal_rgb_space(pl, mem.literal("reflectance"), rgb_cs)
        mem.store_usize(rgb0_slot, r_d_cs)
        codec.write_vec3f(f4, r_d)
    }
    let mid: i32 = scene.scene_add_material(sc, mat)
    if mid < 0 {
        scene.material_free_spectra(mat)
    }
    return mid
}

pub const RENDER_CAMERA_WORLD: i32 = 0

pub const RENDER_WORLD: i32 = 1

pub const RENDER_CAMERA: i32 = 2

// Scene options and the command line use the same case-sensitive values.
pub fn render_space_for_name(name: usize) -> i32 {
    if name != 0 {
        if ffi.lml_str_eq(name, mem.literal("cameraworld")) != 0 {
            return RENDER_CAMERA_WORLD
        }
        if ffi.lml_str_eq(name, mem.literal("world")) != 0 {
            return RENDER_WORLD
        }
        if ffi.lml_str_eq(name, mem.literal("camera")) != 0 {
            return RENDER_CAMERA
        }
    }
    return -1
}

fn camera_finite3(v: rec.Vec3f) -> bool {
    let inf = mem.f32_from_bits(0x7f800000)
    return ffi.fabs_f32(v.x) < inf && ffi.fabs_f32(v.y) < inf && ffi.fabs_f32(v.z) < inf
}

fn camera_matrix_finite(matrix: usize) -> bool {
    var offset: usize = 0
    while offset < layout.SQUARE_MATRIX4_SIZE {
        if !(ffi.fabs_f32(mem.load_f32(matrix + offset)) < mem.f32_from_bits(0x7f800000)) {
            return false
        }
        offset = offset + 4
    }
    return true
}

// Validate both stored directions. Re-invert only the original CTM and
// keep the actual inverse for the camera, including its rounding.
fn camera_endpoint(ctm: usize) -> bool {
    let world = ctm + layout.TRANSFORM_INVERSE
    let scratch = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    if !camera_matrix_finite(ctm) || !camera_matrix_finite(world) {
        return false
    }
    if linalg_shims.mat4_invert(ctm, scratch) == 0 || !camera_matrix_finite(scratch) {
        return false
    }
    // Non-affine transforms are valid if the camera origin stays finite.
    let w = mem.load_f32(world + 60)
    return w != 0.0 && camera_finite3(linalg_shims.mat4_apply_point(world, rec.zero_vec3f()))
}

// A Camera fixes its frame at declaration. A later Option changes the next
// Camera only. The graphics state and named coordinate systems stay in
// world space, and each medium keeps its own declaration-time transform.
fn snapshot_render_space(ctx: usize, state: usize) -> bool {
    let start = ctx + layout.PBRT_PARSE_CTX_WORLD_FROM_CAMERA
    let finish = mem.stack(layout.TRANSFORM_SIZE, 16)
    let c0 = state + layout.PBRT_GFX_STATE_TRANSFORM
    let c1 = state + layout.PBRT_GFX_STATE_END_TRANSFORM
    mem.copy(start, c0 + layout.TRANSFORM_INVERSE, layout.SQUARE_MATRIX4_SIZE)
    mem.copy(start + layout.TRANSFORM_INVERSE, c0, layout.SQUARE_MATRIX4_SIZE)
    mem.copy(finish, c1 + layout.TRANSFORM_INVERSE, layout.SQUARE_MATRIX4_SIZE)
    mem.copy(finish + layout.TRANSFORM_INVERSE, c1, layout.SQUARE_MATRIX4_SIZE)
    if !coordsys_set(ctx, mem.literal("camera"), start, finish) {
        return false
    }
    let t0 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_TRANSFORM_START_TIME)
    let t1 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_TRANSFORM_END_TIME)
    let mode = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_RENDER_SPACE)
    let frame = ctx + layout.PBRT_PARSE_CTX_WORLD_FROM_RENDER
    let world = mem.stack(animated.SIZE, 16)
    let render = mem.stack(animated.SIZE, 16)
    let previous = ctx + layout.PBRT_PARSE_CTX_CAMERA_MOTION
    if !camera_endpoint(c0) || !camera_endpoint(c1) || !animated.init(world, start, finish, t0, t1) || !animated.camera_frame(world, mode, render, frame) {
        // Report only the final declaration, after validating its shutter.
        mem.store_usize(ctx + layout.PBRT_PARSE_CTX_CAMERA_ERROR, mem.literal("Camera transform is invalid or cannot be decomposed.\n"))
        ffi.lml_free(mem.load_usize(previous))
        mem.store_usize(previous, 0)
        linalg_shims.xform_identity(frame)
        codec.write_vec3f(ctx + layout.PBRT_PARSE_CTX_RENDER_ORIGIN, rec.zero_vec3f())
        return true
    }

    // Most stationary cameras require only the original inline transform.
    // Camera-space rendering also needs the frame's rotation for world output.
    var motion: usize = 0
    if mode == RENDER_CAMERA || animated.differs(start, finish) {
        motion = ffi.lml_alloc((animated.SIZE + layout.TRANSFORM_SIZE) as i64)
        if motion == 0 {
            return false
        }
        mem.copy(motion, render, animated.SIZE)
        mem.copy(motion + animated.SIZE, frame, layout.TRANSFORM_SIZE)
    }
    ffi.lml_free(mem.load_usize(previous))
    mem.store_usize(previous, motion)
    let origin = linalg_shims.mat4_apply_point(frame, rec.zero_vec3f())
    codec.write_vec3f(ctx + layout.PBRT_PARSE_CTX_RENDER_ORIGIN, origin)
    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_CAMERA_MEDIUM, mem.load_i32(state + layout.PBRT_GFX_STATE_OUTSIDE_MEDIUM))
    return true
}

fn render_origin(ctx: usize) -> rec.Vec3f {
    let origin: rec.Vec3f = codec.read_vec3f(ctx + layout.PBRT_PARSE_CTX_RENDER_ORIGIN)
    return origin
}

fn render_transform(ctx: usize, world_from_local: usize, out: usize) {
    let rfw: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let wfr_p: usize = ctx + layout.PBRT_PARSE_CTX_WORLD_FROM_RENDER
    mem.copy(rfw + layout.TRANSFORM_MATRIX, wfr_p + layout.TRANSFORM_INVERSE, layout.SQUARE_MATRIX4_SIZE as i64 as usize)
    mem.copy(rfw + layout.TRANSFORM_INVERSE, wfr_p + layout.TRANSFORM_MATRIX, layout.SQUARE_MATRIX4_SIZE as i64 as usize)
    animated.compose(rfw, world_from_local, out)
}

// Match pbrt-v4 BasicSceneBuilder::RenderFromObject: compute m = renderFromWorld * ctm
// and derive mInv by inverting m (falling back to product mInv if singular).
fn render_object_transform(ctx: usize, world_from_local: usize, out: usize) {
    let inv: usize = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    render_transform(ctx, world_from_local, out)
    let ok_value: i32 = linalg_shims.mat4_invert(out + layout.TRANSFORM_MATRIX, inv)
    if ok_value == 0 {
        return
    }
    let iv: rec.SquareMatrix4 = codec.read_square_matrix4(inv)
    codec.write_square_matrix4(out + layout.TRANSFORM_INVERSE, iv)
}

// Geometry in a prototype is already in render space. Conjugate the
// instance CTM: renderFromWorld * worldFromInstance * worldFromRender.
fn instance_transform(ctx: usize, world_from_instance: usize, out: usize) {
    let base: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    render_object_transform(ctx, world_from_instance, base)
    animated.compose(base, ctx + layout.PBRT_PARSE_CTX_WORLD_FROM_RENDER, out)
}

// A projection can name an aspect ratio independently of the film. A valid
// screenwindow always takes precedence, in either parameter order.
fn read_camera_window(ctx: usize, pl: usize) {
    let count = mem.stack(4, 4)
    let aspect = lexer.pl_get_floats(pl, mem.literal("frameaspectratio"), count)
    if aspect != 0 && mem.load_i32(count) != 1 {
        mem.store_usize(ctx + layout.PBRT_PARSE_CTX_CAMERA_ERROR, mem.literal("frameaspectratio requires one value.\n"))
        return
    }
    let window = lexer.pl_get_floats(pl, mem.literal("screenwindow"), count)
    if window != 0 && mem.load_i32(count) == 4 {
        mem.store_i32(ctx + layout.PBRT_PARSE_CTX_HAS_SCREEN_WINDOW, 1)
        mem.store_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_X0, mem.load_f32(window))
        mem.store_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_X1, mem.load_f32(window + 4))
        mem.store_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_Y0, mem.load_f32(window + 8))
        mem.store_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_Y1, mem.load_f32(window + 12))
        return
    }
    if window != 0 {
        args_log.err_value(mem.literal("screenwindow requires four values. Using the frame aspect ratio.\n"))
    }
    if aspect == 0 {
        return
    }
    let frame = mem.load_f32(aspect)
    if frame == 0.0 {
        mem.store_usize(ctx + layout.PBRT_PARSE_CTX_CAMERA_ERROR, mem.literal("frameaspectratio cannot be zero.\n"))
        return
    }
    let x = if frame > 1.0 { frame } else { 1.0 as f32 }
    let y = if frame > 1.0 { 1.0 as f32 } else { 1.0 as f32 / frame }
    if x - x != 0.0 || y - y != 0.0 {
        mem.store_usize(ctx + layout.PBRT_PARSE_CTX_CAMERA_ERROR, mem.literal("frameaspectratio produced a non-finite camera window.\n"))
        return
    }
    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_HAS_SCREEN_WINDOW, 1)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_X0, -x)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_X1, x)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_Y0, -y)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_Y1, y)
}

// v4 constructs only the final camera. Save a pending error or the resolved
// lens path while this file's directory and parameter arena are still live.
// Replacing a camera discards both its validation state and its lens path.
fn read_camera_parameters(ctx: usize, name: usize, pl: usize) {
    let error = ctx + layout.PBRT_PARSE_CTX_CAMERA_ERROR
    let aperture_path = ctx + layout.PBRT_PARSE_CTX_CAMERA_APERTURE_PATH
    ffi.lml_free(mem.load_usize(aperture_path))
    mem.store_usize(aperture_path, 0)
    let path = ctx + layout.PBRT_PARSE_CTX_CAMERA_LENS_PATH
    ffi.lml_free(mem.load_usize(path))
    mem.store_usize(path, 0)
    mem.store_usize(error, 0)
    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_HAS_SCREEN_WINDOW, 0)
    let kind = ctx + layout.PBRT_PARSE_CTX_CAMERA_KIND
    var fov = lexer.pl_get_float(pl, mem.literal("fov"), 90.0)
    if name != 0 && ffi.lml_str_eq(name, mem.literal("perspective")) != 0 {
        mem.store_i32(kind, 0)
        read_camera_window(ctx, pl)
    } else if name != 0 && ffi.lml_str_eq(name, mem.literal("orthographic")) != 0 {
        mem.store_i32(kind, 1)
        read_camera_window(ctx, pl)
    } else if name != 0 && ffi.lml_str_eq(name, mem.literal("spherical")) != 0 {
        mem.store_i32(kind, 2)
        let mapping = lexer.pl_get_str(pl, mem.literal("mapping"), mem.literal("equalarea"))
        if ffi.lml_str_eq(mapping, mem.literal("equirectangular")) != 0 {
            fov = -1.0
        } else if ffi.lml_str_eq(mapping, mem.literal("equalarea")) != 0 {
            fov = 0.0
        } else {
            mem.store_usize(error, mem.literal("Unknown spherical camera mapping. Expected equalarea or equirectangular.\n"))
        }
    } else if name != 0 && ffi.lml_str_eq(name, mem.literal("realistic")) != 0 {
        mem.store_i32(kind, 3)
        let file = lexer.pl_get_str(pl, mem.literal("lensfile"), 0)
        if file == 0 || mem.load_u8(file) == 0 {
            mem.store_usize(error, mem.literal("Realistic camera requires a lensfile.\n"))
        } else {
            let directory = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
            let full = resolve_input(directory, file)
            if full == 0 {
                mem.store_usize(error, mem.literal("Could not resolve realistic camera lensfile.\n"))
            }
            mem.store_usize(path, full)
        }
        let mask = lexer.pl_get_str(pl, mem.literal("aperture"), 0)
        if mask != 0 && mem.load_u8(mask) != 0 {
            if realistic_cam.builtin_aperture(mask) {
                mem.store_usize(aperture_path, ffi.lml_strdup(mask))
            } else {
                let directory = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
                mem.store_usize(aperture_path, resolve_input(directory, mask))
            }
        }
        mem.store_f32(ctx + layout.PBRT_PARSE_CTX_APERTURE_DIAMETER, lexer.pl_get_float(pl, mem.literal("aperturediameter"), 1.0))
        mem.store_f32(ctx + layout.PBRT_PARSE_CTX_FOCUS_DISTANCE, lexer.pl_get_float(pl, mem.literal("focusdistance"), 10.0))
    } else {
        mem.store_usize(error, mem.literal("Unknown camera type.\n"))
    }
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_CAMERA_FOV, fov)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_LENS_RADIUS, lexer.pl_get_float(pl, mem.literal("lensradius"), 0.0))
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_FOCAL_DISTANCE, lexer.pl_get_float(pl, mem.literal("focaldistance"), 1e6))
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_SHUTTER_OPEN, lexer.pl_get_float(pl, mem.literal("shutteropen"), 0.0))
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_SHUTTER_CLOSE, lexer.pl_get_float(pl, mem.literal("shutterclose"), 1.0))
}

fn commit_camera_film(ctx: usize) -> i32 {
    let cs0 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_SHUTTER_OPEN)
    let cs1 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_SHUTTER_CLOSE)
    let exposure = cs1 - cs0
    if !(exposure > 0.0) {
        directive_error(ctx + layout.PBRT_PARSE_CTX_CAMERA_LOCATION, mem.literal("Camera shutter does not open. shutterclose must exceed shutteropen.\n"))
        return 0
    }
    let camera_error = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CAMERA_ERROR)
    if camera_error != 0 {
        directive_error(ctx + layout.PBRT_PARSE_CTX_CAMERA_LOCATION, camera_error)
        return 0
    }
    let render_from_camera: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let sc: usize = mem.load_usize(ctx)
    let f_hc: usize = ctx + layout.PBRT_PARSE_CTX_HAS_CROP
    let f_cx0: usize = ctx + layout.PBRT_PARSE_CTX_CROP_X0
    let f_cx1: usize = ctx + layout.PBRT_PARSE_CTX_CROP_X1
    let f_cy0: usize = ctx + layout.PBRT_PARSE_CTX_CROP_Y0
    let f_cy1: usize = ctx + layout.PBRT_PARSE_CTX_CROP_Y1
    let f_hpb: usize = ctx + layout.PBRT_PARSE_CTX_HAS_PIXEL_BOUNDS
    let f_px0: usize = ctx + layout.PBRT_PARSE_CTX_PIXEL_X0
    let f_px1: usize = ctx + layout.PBRT_PARSE_CTX_PIXEL_X1
    let f_py0: usize = ctx + layout.PBRT_PARSE_CTX_PIXEL_Y0
    let f_py1: usize = ctx + layout.PBRT_PARSE_CTX_PIXEL_Y1
    let f_mc: usize = ctx + layout.PBRT_PARSE_CTX_MAX_COMPONENT
    let f_flt: usize = ctx + layout.PBRT_PARSE_CTX_FILM_FILTER
    let w_raw: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_FILM_WIDTH)
    let h_raw: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_FILM_HEIGHT)
    let qr_f: i32 = mem.load_i32(data.quick_render())
    let is_qr_f: bool = qr_f != 0
    let wq0: i32 = w_raw / 4
    let wq: i32 = if wq0 < 1 { 1 } else { wq0 }
    let hq0: i32 = h_raw / 4
    let hq: i32 = if hq0 < 1 { 1 } else { hq0 }
    let w: i32 = if is_qr_f { wq } else { w_raw }
    let h: i32 = if is_qr_f { hq } else { h_raw }
    let w_ok: bool = w > 0
    if !(w_ok && (h > 0)) {
        return 0
    }
    let npix_ov: rec.I64FlagResult = vec.smul_with_overflow_i64(w as i64, h as i64)
    if npix_ov.flag || (npix_ov.value > 268435456) {
        return 0
    }
    let hc: i32 = mem.load_i32(f_hc)
    let hpb: i32 = mem.load_i32(f_hpb)
    let mc: f32 = mem.load_f32(f_mc)
    var x0_r: i32 = 0
    var y0_r: i32 = 0
    var x1_r: i32 = 0
    var y1_r: i32 = 0
    if hpb != 0 {
        let px0: i32 = mem.load_i32(f_px0)
        let px1: i32 = mem.load_i32(f_px1)
        let py0: i32 = mem.load_i32(f_py0)
        let py1: i32 = mem.load_i32(f_py1)
        x0_r = px0
        y0_r = py0
        x1_r = px1
        y1_r = py1
    } else {
        if hc != 0 {
            let cx0_r: f32 = mem.load_f32(f_cx0)
            let cx1_r: f32 = mem.load_f32(f_cx1)
            let cy0_r: f32 = mem.load_f32(f_cy0)
            let cy1_r: f32 = mem.load_f32(f_cy1)
            let acx0: f32 = ffi.fabs_f32(cx0_r)
            let acx1: f32 = ffi.fabs_f32(cx1_r)
            let acy0: f32 = ffi.fabs_f32(cy0_r)
            let acy1: f32 = ffi.fabs_f32(cy1_r)
            let fc0: bool = acx0 < mem.f32_from_bits(0x7f800000)
            let fc1: bool = acx1 < mem.f32_from_bits(0x7f800000)
            let fc2: bool = acy0 < mem.f32_from_bits(0x7f800000)
            let fc3: bool = acy1 < mem.f32_from_bits(0x7f800000)
            let fc01: bool = fc0 && fc1
            if !(fc01 && (fc2 && fc3)) {
                return 0
            }
            let cx0: f32 = float_bits.clampf(cx0_r, 0.0 as f32, 1.0 as f32)
            let cx1: f32 = float_bits.clampf(cx1_r, 0.0 as f32, 1.0 as f32)
            let cy0: f32 = float_bits.clampf(cy0_r, 0.0 as f32, 1.0 as f32)
            let cy1: f32 = float_bits.clampf(cy1_r, 0.0 as f32, 1.0 as f32)
            let wf: f32 = w as f32
            let hf: f32 = h as f32
            let fx0: f32 = cx0 * wf
            let fx1: f32 = cx1 * wf
            let fy0: f32 = cy0 * hf
            let fy1: f32 = cy1 * hf
            let fx0c: f32 = ffi.lml_ceilf(fx0)
            let fx1c: f32 = ffi.lml_ceilf(fx1)
            let fy0c: f32 = ffi.lml_ceilf(fy0)
            let fy1c: f32 = ffi.lml_ceilf(fy1)
            let ix0: i32 = fx0c as i32
            let ix1: i32 = fx1c as i32
            let iy0: i32 = fy0c as i32
            let iy1: i32 = fy1c as i32
            x0_r = ix0
            y0_r = iy0
            x1_r = ix1
            y1_r = iy1
        } else {
            x0_r = 0
            y0_r = 0
            x1_r = w
            y1_r = h
        }
    }
    let x0_a: i32 = if x0_r < 0 { 0 } else { x0_r }
    let x0: i32 = if x0_a > w { w } else { x0_a }
    let x1_a: i32 = if x1_r < 0 { 0 } else { x1_r }
    let x1: i32 = if x1_a > w { w } else { x1_a }
    let y0_a: i32 = if y0_r < 0 { 0 } else { y0_r }
    let y0: i32 = if y0_a > h { h } else { y0_a }
    let y1_a: i32 = if y1_r < 0 { 0 } else { y1_r }
    let y1: i32 = if y1_a > h { h } else { y1_a }
    let emp_x: bool = x0 >= x1
    if emp_x || (y0 >= y1) {
        args_log.err_value(mem.literal("Empty pixel bounds.\n"))
        return 0
    }
    let sc_film: usize = sc + layout.PBRT_SCENE_FILM
    film_camera.film_free(sc_film)
    let fok: i32 = film_camera.film_init(sc_film, w, h, x0, y0, x1, y1, mc, f_flt)
    if fok == 0 {
        return 0
    }
    let fk_v: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_FILM_FLAGS)
    mem.store_i32(sc_film + layout.PBRT_FILM_FLAGS, fk_v)
    let fo: rec.FilmOptions = codec.read_film_options(ctx + layout.PBRT_PARSE_CTX_FILM_OPTIONS)
    codec.write_film_options(sc_film + layout.PBRT_FILM_OPTIONS, fo)
    var ck = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_CAMERA_KIND)
    if ck == 3 {
        let file = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CAMERA_LENS_PATH)
        let aperture = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_APERTURE_DIAMETER)
        let focus = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_FOCUS_DISTANCE)
        // Compute the exit pupil once, using the final film dimensions.
        let diagonal = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_FILM_DIAGONAL)
        let mask = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CAMERA_APERTURE_PATH)
        let lens = realistic_cam.realistic_lens_load_mask(file, aperture, focus, diagonal, mask)
        if lens < 0 {
            directive_error(ctx + layout.PBRT_PARSE_CTX_CAMERA_LOCATION, mem.literal("Could not read realistic camera lensfile.\n"))
            return 0
        }
        ck = lens + 3
    }
    let sc_cam: usize = sc + layout.PBRT_SCENE_CAMERA
    let cfov: f32 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_CAMERA_FOV)
    let clr: f32 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_LENS_RADIUS)
    let cfd: f32 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_FOCAL_DISTANCE)
    let cm: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_CAMERA_MEDIUM)
    let chsw: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_HAS_SCREEN_WINDOW)
    let csw0: f32 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_X0)
    let csw1: f32 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_X1)
    let csw2: f32 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_Y0)
    let csw3: f32 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_SCREEN_Y1)
    let f_iso_v: f32 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_FILM_ISO)
    film_camera.film_set_imaging_ratio(sc_film, (exposure * f_iso_v) / 100.0)
    let f_wb_v: f32 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_WHITE_BALANCE)
    film_camera.film_set_whitebalance(sc_film, f_wb_v)
    let f_sid_v: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_SENSOR_ID)
    film_camera.film_set_sensor_id(sc_film, f_sid_v)
    render_transform(ctx, ctx + layout.PBRT_PARSE_CTX_WORLD_FROM_CAMERA, render_from_camera)
    // Transfer ownership only after the camera and film have passed validation.
    ffi.lml_free(mem.load_usize(sc_cam + layout.PBRT_CAMERA_MOTION))
    film_camera.camera_init(sc_cam, ck, render_from_camera, cfov, w, h, clr, cfd, cs0, cs1, cm, chsw, csw0, csw1, csw2, csw3)
    let pending = ctx + layout.PBRT_PARSE_CTX_CAMERA_MOTION
    mem.store_usize(sc_cam + layout.PBRT_CAMERA_MOTION, mem.load_usize(pending))
    mem.store_usize(pending, 0)
    let world_origin: rec.Vec3f = render_origin(ctx)
    codec.write_vec3f(sc_cam + layout.PBRT_CAMERA_RENDER_ORIGIN, world_origin)
    let ik_c: i32 = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND)
    if ik_c == 8 && mem.load_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT) == 0 {
        let mutations = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_MLT_MUTATIONS_PER_PIXEL)
        if mutations > 0 {
            mem.store_i32(sc + layout.PBRT_SCENE_SPP, mutations)
        }
    }
    return 1
}

fn maybe_attach_area_light(ctx: usize, id: i32) {
    attach_emitter(ctx, id, false)
}

// Exact v4 DiffuseAreaLight::Create average image luminance (y, x, c=0..2 scan order).
fn area_image_avg_luminance(img: usize) -> f32 {
    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let w_bad: bool = w <= 0
    if w_bad || (h <= 0) {
        return 0.0 as f32
    }
    let csid: i32 = mem.load_i32(img + layout.PBRT_IMAGE_COLOR_SPACE)
    let cs: usize = spectrum.colorspace_for_image(csid)
    let ly0p: usize = cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB + layout.SQUARE_MATRIX3_ELEMENTS + 12
    let ly1p: usize = cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB + layout.SQUARE_MATRIX3_ELEMENTS + 16
    let ly2p: usize = cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB + layout.SQUARE_MATRIX3_ELEMENTS + 20
    let ly0: f32 = mem.load_f32(ly0p)
    let ly1: f32 = mem.load_f32(ly1p)
    let ly2: f32 = mem.load_f32(ly2p)
    var y: i32 = 0
    var sum_y: f32 = 0.0 as f32
    while !(y >= h) {
        var x: i32 = 0
        var sum_x0: f32 = sum_y
        var sum_x: f32 = 0.0
        loop {
            let c0: f32 = image_io.image_get_channel(img, x, y, 0, 1)
            let s0: f32 = sum_x0 + (c0 * ly0)
            let c1: f32 = image_io.image_get_channel(img, x, y, 1, 1)
            let s1: f32 = s0 + (c1 * ly1)
            let c2: f32 = image_io.image_get_channel(img, x, y, 2, 1)
            sum_x = s1 + (c2 * ly2)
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
    let npix_f: f32 = (w as u32 as i64 * h as u32 as i64) as u64 as f32
    return sum_y / npix_f
}

// v4 BasicScene::CreateLights emits one light per final shape, followed by
// the non-area lights. Displacement can split an emissive triangle after
// parsing, so expand only once, after subdivision. Keep mesh storage shared.
fn expand_area_lights(sc: usize) -> i32 {
    let lp: usize = sc + layout.PBRT_SCENE_LIGHTS
    let np: usize = sc + layout.PBRT_SCENE_N_LIGHTS
    let cp: usize = sc + layout.PBRT_SCENE_CAP_LIGHTS
    let old: usize = mem.load_usize(lp)
    let count: i32 = mem.load_i32(np)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    let shapes_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_SHAPES)
    var i: i32 = 0
    var areas: i64 = 0
    var others: i32 = 0
    while i < count {
        let src: usize = old + i as usize * layout.PBRT_LIGHT_SIZE
        let kind: i32 = mem.load_i32(src)
        var n: i64 = 0
        if kind == 3 {
            let idx: i32 = mem.load_i32(src + layout.PBRT_LIGHT_MESH_ID)
            if idx >= 0 {
                let ntp: usize = meshes + idx as usize * layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_N_TRIS
                let nt: i32 = mem.load_i32(ntp)
                let nt64: i64 = nt as u32 as i64
                n = nt64
            } else {
                n = 1
            }
        } else {
            n = 0
        }
        let sum: i64 = areas + n
        let next_other: i32 = others + (kind != 3) as i32
        let inc: i32 = i + 1
        i = inc
        areas = sum
        others = next_other
    }
    if others == count {
        return 1
    }
    let total: i64 = areas + others as u32 as i64
    if !(total as u64 <= 2147483647 as u64) {
        return 0
    }
    let lights: usize = ffi.lml_alloc_zero_with_hugepage_hint((total as usize * layout.PBRT_LIGHT_SIZE) as i64)
    let oom: bool = lights == 0
    if oom && (total != 0) {
        return 0
    }
    let size: i64 = layout.PBRT_LIGHT_SIZE as i64
    let first_other: i32 = areas as i32
    var j: i32 = 0
    var base: i32 = 0
    var tail: i32 = first_other
    while j < count {
        let source: usize = old + j as usize * layout.PBRT_LIGHT_SIZE
        let k: i32 = mem.load_i32(source)
        var base1: i32 = 0
        var tail1: i32 = 0
        if k == 3 {
            let id: i32 = mem.load_i32(source + layout.PBRT_LIGHT_MESH_ID)
            let triangles: bool = id >= 0
            var len_value: i32 = 0
            if triangles {
                let num_p: usize = meshes + id as usize * layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_N_TRIS
                let num: i32 = mem.load_i32(num_p)
                let lid_p: usize = meshes + id as usize * layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE
                mem.store_i32(lid_p, if num == 0 { -1 } else { base })
                len_value = num
            } else {
                let shape_p: usize = shapes_2 + (id ^ - 1) as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_AREA_LIGHT_ID
                mem.store_i32(shape_p, base)
                len_value = 1
            }
            let limit: i32 = base + len_value
            let src_pwr: f32 = mem.load_f32(source + layout.PBRT_LIGHT_PHOTOMETRIC_PROXY)
            let src_img: usize = mem.load_usize(source + layout.PBRT_LIGHT_AUX)
            let has_len: bool = len_value > 0
            let src_hp: bool = src_pwr > 0.0 as f32
            let src_hi: bool = src_img != 0
            var ke_img: f32 = 0.0
            if (has_len && src_hp) && src_hi {
                let ke_img_c: f32 = area_image_avg_luminance(src_img)
                ke_img = ke_img_c
            } else {
                ke_img = 1.0 as f32
            }
            var at: i32 = base
            loop {
                if !(at < limit) {
                    base1 = limit
                    tail1 = tail
                    break
                }
                let light: usize = lights + at as usize * layout.PBRT_LIGHT_SIZE
                mem.copy(light, source, size as usize)
                let face: i32 = at - base
                mem.store_i32(light + layout.PBRT_LIGHT_P1, face)
                let pwr_p: usize = light + layout.PBRT_LIGHT_PHOTOMETRIC_PROXY
                let pwr_v: f32 = mem.load_f32(pwr_p)
                if pwr_v > 0.0 as f32 {
                    var area_pw: f32 = 0.0
                    if triangles {
                        let area_t: f32 = shapes.tri_area(meshes + id as usize * layout.PBRT_TRI_MESH_SIZE, face)
                        area_pw = area_t
                    } else {
                        let area_s: f32 = shapes.shape_area(shapes_2 + (id ^ - 1) as usize * layout.PBRT_SHAPE_SIZE)
                        area_pw = area_s
                    }
                    let fl_pw: i32 = mem.load_i32(light + layout.PBRT_LIGHT_FLAGS)
                    let ts_m: f32 = if (fl_pw & 1) != 0 { 2.0 as f32 } else { 1.0 as f32 }
                    let ke: f32 = ke_img * ((ts_m * area_pw) * 3.1415927 as f32)
                    if ke > 0.0 as f32 {
                        let l3_pw: usize = light + layout.PBRT_LIGHT_SCALE
                        let sc_old: f32 = mem.load_f32(l3_pw)
                        mem.store_f32(l3_pw, sc_old * (pwr_v / ke))
                    }
                }
                mem.store_f32(pwr_p, 0.0 as f32)
                let at1: i32 = at + 1
                at = at1
            }
        } else {
            mem.copy(lights + tail as usize * layout.PBRT_LIGHT_SIZE, source, size as usize)
            let tail_inc: i32 = tail + 1
            base1 = base
            tail1 = tail_inc
        }
        let j1: i32 = j + 1
        j = j1
        base = base1
        tail = tail1
    }
    let total32: i32 = total as i32
    mem.store_usize(lp, lights)
    mem.store_i32(np, total32)
    mem.store_i32(cp, total32)
    ffi.lml_free(old)
    return 1
}

fn cur_state_is_interface_mat(ctx: usize) -> bool {
    let sc: usize = mem.load_usize(ctx)
    let st: usize = cur_state(ctx)
    let mat_id: i32 = mem.load_i32(st + layout.PBRT_GFX_STATE_MATERIAL_ID)
    if mat_id < 0 {
        return true
    }
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let nmats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let bad_ptr: bool = mats == 0
    if bad_ptr || (mat_id >= nmats) {
        return false
    }
    let mp: usize = mats + mat_id as i64 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_KIND
    let mk: i32 = mem.load_i32(mp)
    return mk == 6
}

// v4 folds an identity FloatScaledTexture to its other operand. Track
// constant zero or one in Scale options for emitters without changing
// the texture graph used by the hit mask or by material baking.
const ALPHA_ZERO: i32 = 4
const ALPHA_ONE: i32 = 8

fn alpha_constant_class(sc: usize, tid: i32, literal: f32) -> i32 {
    var value = literal
    if tid >= 0 {
        let table = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        if table == 0 || tid >= mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES) { return 0 }
        let tex = table + tid as usize * layout.PBRT_TEXTURE_SIZE
        let kind = mem.load_i32(tex + layout.PBRT_TEXTURE_KIND)
        if kind == 4 {
            let data = mem.load_usize(tex + layout.PBRT_TEXTURE_EXTRA)
            if data == 0 { return 0 }
            return mem.load_i32(data + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM) & (ALPHA_ZERO | ALPHA_ONE)
        }
        if kind != 0 { return 0 }
        value = mem.load_f32(tex + layout.PBRT_TEXTURE_VALUE)
    }
    if value == 0.0 { return ALPHA_ZERO }
    return if value == 1.0 { ALPHA_ONE } else { 0 }
}

// Keep indices while the scene arrays can move. Shapes use ~id and meshes use id.
fn attach_emitter(ctx: usize, id: i32, is_shape: bool) {
    let ctm: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let lt: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    let cp_al: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_PROTO)
    let in_pr_al: bool = cp_al != 0
    let mesh_id: i32 = if is_shape { id ^ - 1 } else { id }
    if (id < 0) || in_pr_al {
        return
    }
    let st: usize = cur_state(ctx)
    let has: i32 = mem.load_i32(st + layout.PBRT_GFX_STATE_HAS_AREA_LIGHT)
    if has == 0 {
        return
    }
    let is_if_al: bool = cur_state_is_interface_mat(ctx)
    if is_if_al {
        return
    }
    let sc: usize = mem.load_usize(ctx)
    mem.fill(lt, 0, layout.PBRT_LIGHT_SIZE as i64 as usize)
    let rgb_state: usize = cur_state(ctx)
    let rgb_cs: usize = mem.load_usize(rgb_state + layout.PBRT_GFX_STATE_LIGHT_SOURCE)
    mem.store_usize(lt + layout.PBRT_LIGHT_SPECTRUM_TABLE, rgb_cs)
    let l0: usize = lt + layout.PBRT_LIGHT_KIND
    let l1: usize = lt + layout.PBRT_LIGHT_RENDER_FROM_LIGHT
    let l2: usize = lt + layout.PBRT_LIGHT_RGB
    let l3: usize = lt + layout.PBRT_LIGHT_SCALE
    let l8: usize = lt + layout.PBRT_LIGHT_MESH_ID
    let l9: usize = lt + layout.PBRT_LIGHT_FLAGS
    let l10: usize = lt + layout.PBRT_LIGHT_MEDIUM_ID
    render_object_transform(ctx, st + layout.PBRT_GFX_STATE_TRANSFORM, ctm)
    let aL: rec.Vec3f = codec.read_vec3f(st + layout.PBRT_GFX_STATE_AREA_RADIANCE)
    let aS: f32 = mem.load_f32(st + layout.PBRT_GFX_STATE_AREA_SCALE)
    let aT: i32 = mem.load_i32(st + layout.PBRT_GFX_STATE_TWO_SIDED)
    let oM: i32 = mem.load_i32(st + layout.PBRT_GFX_STATE_OUTSIDE_MEDIUM)
    let tag: i32 = mem.load_i32(st + layout.PBRT_GFX_STATE_SOURCE_KIND)
    mem.store_i32(lt + layout.PBRT_LIGHT_SPECTRUM_KIND, tag)
    let idx: i64 = id as u32 as i64
    var al_mf8p: usize = 0
    var alp: usize = 0
    if is_shape {
        let shapes_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_SHAPES)
        let sh_flags: usize = shapes_2 + idx as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_REVERSE_ORIENT
        let sh_lid: usize = shapes_2 + idx as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_AREA_LIGHT_ID
        al_mf8p = sh_flags
        alp = sh_lid
    } else {
        let al_meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
        let m_flags: usize = al_meshes + idx as usize * layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_REVERSE_ORIENT
        let m_lid: usize = al_meshes + idx as usize * layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE
        al_mf8p = m_flags
        alp = m_lid
    }
    let al_mf8: i32 = mem.load_i32(al_mf8p)
    let al_ab: i32 = (al_mf8 as u32 >> 1 as u32) as i32
    let alpha = alpha_constant_class(sc, al_ab - 1, 1.0)
    let al_inv = if alpha == ALPHA_ZERO { 2 } else { 0 }
    let aT_pk: i32 = (aT & 1) | al_inv
    mem.store_i32(l0, 3)
    mem.copy(l1, ctm, layout.TRANSFORM_SIZE as i64 as usize)
    codec.write_vec3f(l2, aL)
    mem.store_f32(l3, aS)
    mem.store_i32(l8, mesh_id)
    mem.store_i32(l9, aT_pk)
    mem.store_i32(l10, oM)
    let apw_v: f32 = mem.load_f32(st + layout.PBRT_GFX_STATE_AREA_POWER)
    mem.store_f32(lt + layout.PBRT_LIGHT_PHOTOMETRIC_PROXY, apw_v)
    let aimg: usize = mem.load_usize(st + layout.PBRT_GFX_STATE_AREA_IMAGE)
    mem.store_usize(lt + layout.PBRT_LIGHT_AUX, aimg)
    let lid: i32 = scene.scene_add_light(sc, lt)
    if lid < 0 {
        return
    }
    mem.store_i32(alp, lid)
}

fn parse_area_light_source(ctx: usize, pl: usize) -> bool {
    let sc: usize = mem.load_usize(ctx)
    let st: usize = cur_state(ctx)
    let al_sc: f32 = lexer.pl_get_float(pl, mem.literal("scale"), 1.0 as f32)
    let al_ts: i32 = lexer.pl_get_int(pl, mem.literal("twosided"), 0)
    let al_pwr: f32 = lexer.pl_get_float(pl, mem.literal("power"), -1.0 as f32)
    let al_fn: usize = lexer.pl_get_str(pl, mem.literal("filename"), 0)
    if al_fn != 0 {
        let c0: u8 = mem.load_u8(al_fn)
        if c0 != 0 {
            let has_L: usize = lexer.pl_find(pl, mem.literal("L"))
            if has_L != 0 {
                return false
            }
            let cdir: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
            let full: usize = resolve_input(cdir, al_fn)
            if full == 0 {
                return false
            }
            let img: usize = ffi.lml_alloc_zero(40)
            if img == 0 {
                ffi.lml_free(full)
                return false
            }
            let iok: i32 = image.image_read_rgb(full, img, 1)
            ffi.lml_free(full)
            if iok != 0 {
                let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
                let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
                let ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
                let pix: usize = mem.load_usize(img + layout.PBRT_IMAGE_PIXELS)
                let bw: bool = w <= 0
                let bh: bool = h <= 0
                let bc: bool = ch < 3
                let bp: bool = pix == 0
                let b0: bool = bw || bh
                if !(b0 || (bc || bp)) {
                    let nf: i32 = image.image_has_nonfinite(img)
                    if nf == 0 {
                        let iid: i32 = scene.scene_add_image(sc, img)
                        if !(iid < 0) {
                            let csid: i32 = mem.load_i32(img + layout.PBRT_IMAGE_COLOR_SPACE)
                            let img_cs: usize = spectrum.colorspace_for_image(csid)
                            let phot: f32 = spectrum.colorspace_illuminant_photometric(img_cs)
                            let phot_ok: bool = phot > 0.0 as f32
                            let sc_norm: f32 = if phot_ok { al_sc / phot } else { al_sc }
                            let one: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
                            mem.store_i32(st + layout.PBRT_GFX_STATE_HAS_AREA_LIGHT, 1)
                            codec.write_vec3f(st + layout.PBRT_GFX_STATE_AREA_RADIANCE, one)
                            mem.store_f32(st + layout.PBRT_GFX_STATE_AREA_SCALE, sc_norm)
                            mem.store_i32(st + layout.PBRT_GFX_STATE_TWO_SIDED, al_ts)
                            mem.store_usize(st + layout.PBRT_GFX_STATE_LIGHT_SOURCE, img_cs)
                            mem.store_i32(st + layout.PBRT_GFX_STATE_SOURCE_KIND, 0)
                            mem.store_f32(st + layout.PBRT_GFX_STATE_AREA_POWER, al_pwr)
                            mem.store_usize(st + layout.PBRT_GFX_STATE_AREA_IMAGE, img)
                            return true
                        }
                    }
                }
            }
            ffi.lml_img_free(img)
            ffi.lml_free(img)
            return false
        }
    }
    let al_cs: usize = mem.load_usize(st + layout.PBRT_GFX_STATE_RGB_SPACE)
    mem.store_i32(st + layout.PBRT_GFX_STATE_HAS_AREA_LIGHT, 1)
    mem.store_i32(st + layout.PBRT_GFX_STATE_TWO_SIDED, al_ts)
    mem.store_f32(st + layout.PBRT_GFX_STATE_AREA_POWER, al_pwr)
    mem.store_usize(st + layout.PBRT_GFX_STATE_AREA_IMAGE, 0)
    let al_ok: bool = parse_emission(sc, pl, mem.literal("L"), al_cs, al_sc, st + layout.PBRT_GFX_STATE_AREA_RADIANCE, st + layout.PBRT_GFX_STATE_AREA_SCALE, st + layout.PBRT_GFX_STATE_LIGHT_SOURCE, st + layout.PBRT_GFX_STATE_SOURCE_KIND)
    return al_ok
}

fn tessellate_curve_area_light(ctx: usize, curve: usize, nseg: i32) {
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let sc: usize = mem.load_usize(ctx)
    if !(nseg > 0) {
        return
    }
    mem.fill(mesh, 0, layout.PBRT_TRI_MESH_SIZE as i64 as usize)
    let p0: rec.Vec3f = codec.read_vec3f(curve + layout.PBRT_CURVE_CP0)
    let p1: rec.Vec3f = codec.read_vec3f(curve + layout.PBRT_CURVE_CP1)
    let p2: rec.Vec3f = codec.read_vec3f(curve + layout.PBRT_CURVE_CP2)
    let p3: rec.Vec3f = codec.read_vec3f(curve + layout.PBRT_CURVE_CP3)
    let w0: f32 = mem.load_f32(curve + layout.PBRT_CURVE_W0)
    let w1: f32 = mem.load_f32(curve + layout.PBRT_CURVE_W1)
    let mat_id: i32 = mem.load_i32(curve + layout.PBRT_CURVE_MAT_ID)
    let rev: i32 = mem.load_i32(curve + layout.PBRT_CURVE_REVERSE_ORIENT)
    let imed: i32 = mem.load_i32(curve + layout.PBRT_CURVE_INSIDE_MED_ID)
    let omed: i32 = mem.load_i32(curve + layout.PBRT_CURVE_OUTSIDE_MED_ID)
    let nv: i32 = (nseg + 1) << 1
    let nt: i32 = nseg << 1
    let pbytes: i64 = nv as i64 * layout.VEC3F_SIZE as i64
    let ibytes: i64 = nt as i64 * 12
    let dstP: usize = ffi.lml_alloc_zero_with_hugepage_hint(pbytes)
    let dstI: usize = ffi.lml_alloc_zero_with_hugepage_hint(ibytes)
    let bad_p: bool = dstP == 0
    if !(bad_p || (dstI == 0)) {
        var k: i32 = 0
        var j: i32 = 0
        loop {
            if k > nseg {
                j = 0
                break
            }
            let t: f32 = k as f32 / nseg as f32
            let om: f32 = 1.0 as f32 - t
            let om2: f32 = om * om
            let om3: f32 = om2 * om
            let t2: f32 = t * t
            let t3: f32 = t2 * t
            let b1t: f32 = (3.0 as f32 * om2) * t
            let b2t: f32 = (3.0 as f32 * om) * t2
            let c0: rec.Vec3f = linalg_shims.vec3_scale(p0, om3)
            let c1: rec.Vec3f = linalg_shims.vec3_scale(p1, b1t)
            let c2: rec.Vec3f = linalg_shims.vec3_scale(p2, b2t)
            let c3: rec.Vec3f = linalg_shims.vec3_scale(p3, t3)
            let s01: rec.Vec3f = linalg_shims.vec3_add(c0, c1)
            let s23: rec.Vec3f = linalg_shims.vec3_add(c2, c3)
            let pt: rec.Vec3f = linalg_shims.vec3_add(s01, s23)
            let d01: rec.Vec3f = linalg_shims.vec3_sub(p1, p0)
            let d12: rec.Vec3f = linalg_shims.vec3_sub(p2, p1)
            let d23: rec.Vec3f = linalg_shims.vec3_sub(p3, p2)
            let k0: f32 = 3.0 as f32 * om2
            let k1t: f32 = (6.0 as f32 * om) * t
            let k2: f32 = 3.0 as f32 * t2
            let td0: rec.Vec3f = linalg_shims.vec3_scale(d01, k0)
            let td1: rec.Vec3f = linalg_shims.vec3_scale(d12, k1t)
            let td2: rec.Vec3f = linalg_shims.vec3_scale(d23, k2)
            let ta: rec.Vec3f = linalg_shims.vec3_add(td0, td1)
            let tan: rec.Vec3f = linalg_shims.vec3_add(ta, td2)
            let tan_n: rec.Vec3f = linalg_shims.vec3_normalize(tan)
            let aty: f32 = ffi.fabs_f32(tan_n.y)
            let use_x: bool = aty > 0.9 as f32
            let up_y: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
            let up_x: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
            let up: rec.Vec3f = if use_x { up_x } else { up_y }
            let side0: rec.Vec3f = linalg_shims.vec3_cross(tan_n, up)
            let side: rec.Vec3f = linalg_shims.vec3_normalize(side0)
            let off: rec.Vec3f = linalg_shims.vec3_scale(side, (w0 + (t * (w1 - w0))) * 0.5 as f32)
            let vL: rec.Vec3f = linalg_shims.vec3_sub(pt, off)
            let vR: rec.Vec3f = linalg_shims.vec3_add(pt, off)
            let kv0: i32 = k << 1
            let kv1: i32 = kv0 + 1
            codec.write_vec3f(dstP + kv0 as i64 as usize * layout.VEC3F_SIZE, vL)
            codec.write_vec3f(dstP + kv1 as i64 as usize * layout.VEC3F_SIZE, vR)
            let k1: i32 = k + 1
            k = k1
        }
        while !(j >= nseg) {
            let jv0: i32 = j << 1
            let jv1: i32 = jv0 + 1
            let jv2: i32 = jv0 + 2
            let jv3: i32 = jv0 + 3
            let ip0: usize = dstI + (j * 6) as i64 as usize * 4
            mem.store_i32(ip0, jv0)
            mem.store_i32(ip0 + 4, jv1)
            mem.store_i32(ip0 + 8, jv3)
            mem.store_i32(ip0 + 12, jv0)
            mem.store_i32(ip0 + 16, jv3)
            mem.store_i32(ip0 + 20, jv2)
            let j1: i32 = j + 1
            j = j1
        }
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS, nv)
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS, nt)
        mem.store_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS, dstP)
        mem.store_usize(mesh + layout.PBRT_TRI_MESH_NORMALS, 0)
        mem.store_usize(mesh + layout.PBRT_TRI_MESH_UV, 0)
        mem.store_usize(mesh + layout.PBRT_TRI_MESH_INDICES, dstI)
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID, mat_id)
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE, -1)
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT, rev)
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID, imed)
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID, omed)
        let mid: i32 = scene.scene_add_mesh(sc, mesh)
        if mid >= 0 {
            maybe_attach_area_light(ctx, mid)
            return
        }
    }
    ffi.lml_free(dstP)
    ffi.lml_free(dstI)
}

// Split displaced quads while the PLY library still owns Float32 positions.
// Its splitter duplicates each face ID before further mesh refinement.
// Scene shapes retain only triangles and quads, along with their own face IDs.
const PLY_TRIANGLES_AND_QUADS: i32 = 1

fn read_ply_faces(path: usize, tq: usize, displace: bool) -> bool {
    if ffi.lml_ply_triquad_read_file_with_flags(path, tq, PLY_TRIANGLES_AND_QUADS) == 0 {
        return false
    }
    if displace && mem.load_i32(tq + layout.LML_PLY_TRI_QUAD_MESH_N_QUADS) != 0 {
        // An untagged mixed mesh must retain the old interleaved primitive order.
        let mixed = mem.load_i32(tq + layout.LML_PLY_TRI_QUAD_MESH_N_TRIANGLES) != 0
        let untagged = mem.load_usize(tq + layout.LML_PLY_TRI_QUAD_MESH_FACES) == 0
        if (mixed && untagged) || ffi.lml_ply_triquad_triangulate_inplace(tq) == 0 {
            ffi.lml_ply_triquad_free(tq)
            return false
        }
    }
    return true
}

fn read_displaced_ply(path: usize, mesh: usize) -> bool {
    let tq = mem.stack(layout.LML_PLY_TRI_QUAD_MESH_SIZE, 8)
    if !read_ply_faces(path, tq, true) {
        // Retain the same face filter when preserving interleaved primitive order.
        return image.ply_read_with_flags(path, mesh, PLY_TRIANGLES_AND_QUADS) != 0
    }
    let taken = take_triangles(mesh, tq)
    ffi.lml_ply_triquad_free(tq)
    return taken
}

// Keep the scene or prototype order when copying a temporary mesh's face map.
fn set_face_map_flag(mesh: usize, mapped: bool) {
    if mapped {
        let order = mesh + layout.PBRT_TRI_MESH_ORDER
        mem.store_i32(order, mem.load_i32(order) | (-2147483647 - 1))
    }
}

// PLY stores triangle face IDs before the quad IDs. Append just the triangle
// IDs to our index buffer, as for inline meshes. On failure tq still owns
// all buffers, including the original indices.
fn take_triangles(mesh: usize, tq: usize) -> bool {
    let ip: usize = tq + layout.LML_PLY_TRI_QUAD_MESH_TRIANGLES
    let nt: i32 = mem.load_i32(tq + layout.LML_PLY_TRI_QUAD_MESH_N_TRIANGLES)
    let count: i32 = (nt as u32 / 3 as u32) as i32
    let ids = mem.load_usize(tq + layout.LML_PLY_TRI_QUAD_MESH_FACES)
    var idx = mem.load_usize(ip)
    if ids != 0 {
        idx = ffi.lml_realloc(idx, count as i64 * 16)
        if idx == 0 {
            return false
        }
        mem.copy(idx + nt as usize * 4, ids, count as usize * 4)
    }
    mem.copy(mesh, tq, 32 as usize)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS, count)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_INDICES, idx)
    set_face_map_flag(mesh, ids != 0)
    mem.fill(tq + layout.LML_PLY_TRI_QUAD_MESH_POSITIONS, 0, 24 as usize)
    mem.store_usize(ip, 0)
    return true
}

// A shape image changes the proposal only. Average all channels and read
// the rows bottom to top, independently of the area light's radiance map.
fn read_patch_distribution(ctx: usize, filename: usize) -> usize {
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    mem.fill(img, 0, layout.PBRT_IMAGE_SIZE)
    let full = resolve_input(mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR), filename)
    if full == 0 { return 0 }
    let decoded = image_io.image_read(full, img)
    ffi.lml_free(full)
    if decoded == 0 { return 0 }
    let w = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let nc = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
    let count = w as i64 * h as i64
    if w <= 0 || h <= 0 || nc <= 0 || count > 268435456 {
        ffi.lml_img_free(img)
        return 0
    }
    let weights = ffi.lml_alloc_zero_with_hugepage_hint(count * 4)
    if weights == 0 {
        ffi.lml_img_free(img)
        return 0
    }
    var y: i32 = 0
    while y < h {
        var x: i32 = 0
        while x < w {
            var sum: f32 = 0.0
            var c: i32 = 0
            while c < nc {
                sum = sum + image_io.image_get_channel(img, x, h - 1 - y, c, 1)
                c = c + 1
            }
            mem.store_f32(weights + (y * w + x) as usize * 4, sum / nc as f32)
            x = x + 1
        }
        y = y + 1
    }
    ffi.lml_img_free(img)
    let dist = scene.patch_distribution(mem.load_usize(ctx), weights, w, h)
    ffi.lml_free(weights)
    return dist
}

// The inline bilinearmesh and PLY loaders both supply p00,p10,p01,p11 indices.
fn append_patches(ctx: usize, proto: usize, ctm: usize, bl_swh: i32, mat_id: i32, bl_f11: i32, imed: i32, omed: i32, emissive: bool, bl_nv: i32, bpPf: usize, bpNf: usize, bpUf: usize, bl_nq: i32, bpIi: usize, bpFi: usize, distribution: usize) {
    let shape: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    let sc: usize = mem.load_usize(ctx)
    let in_proto: bool = proto != 0
    let ctm_m: usize = ctm + layout.TRANSFORM_MATRIX
    let bpdsz: i64 = layout.BILINEAR_PATCH_DATA_SIZE as i64
    let bshsz: i64 = layout.PBRT_SHAPE_SIZE as i64
    var qi: i32 = 0
    while !(qi >= bl_nq) {
        var iv0: i32 = 0
        var iv1: i32 = 0
        var iv2: i32 = 0
        var iv3: i32 = 0
        if bpIi != 0 {
            let ip0: usize = bpIi + (qi as u32 as i64 << 2) as usize * 4
            let v0_l: i32 = mem.load_i32(ip0)
            let v1_l: i32 = mem.load_i32(ip0 + 4)
            let v2_l: i32 = mem.load_i32(ip0 + 8)
            let v3_l: i32 = mem.load_i32(ip0 + 12)
            iv0 = v0_l
            iv1 = v1_l
            iv2 = v2_l
            iv3 = v3_l
        } else {
            iv0 = 0
            iv1 = 1
            iv2 = 2
            iv3 = 3
        }
        let ok0: bool = iv0 as u32 < bl_nv as u32
        let ok1: bool = iv1 as u32 < bl_nv as u32
        let ok2: bool = iv2 as u32 < bl_nv as u32
        let ok3: bool = iv3 as u32 < bl_nv as u32
        let ok01: bool = ok0 && ok1
        if ok01 && (ok2 && ok3) {
            let i0_64: i64 = iv0 as i64
            let i1_64: i64 = iv1 as i64
            let i2_64: i64 = iv2 as i64
            let i3_64: i64 = iv3 as i64
            let o0: i64 = i0_64 * 3
            let o1: i64 = i1_64 * 3
            let o2: i64 = i2_64 * 3
            let o3: i64 = i3_64 * 3
            let p00_l: rec.Vec3f = codec.read_vec3f(bpPf + o0 as usize * 4)
            let p10_l: rec.Vec3f = codec.read_vec3f(bpPf + o1 as usize * 4)
            let p01_l: rec.Vec3f = codec.read_vec3f(bpPf + o2 as usize * 4)
            let p11_l: rec.Vec3f = codec.read_vec3f(bpPf + o3 as usize * 4)
            let p00_w: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, p00_l)
            let p01_w: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, p01_l)
            let p10_w: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, p10_l)
            let p11_w: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, p11_l)
            let bpd: usize = ffi.lml_alloc_zero_with_hugepage_hint(bpdsz)
            if bpd != 0 {
                codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_P00, p00_w)
                codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_P01, p01_w)
                codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_P10, p10_w)
                codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_P11, p11_w)
                if bpNf != 0 {
                    let n00_l: rec.Vec3f = codec.read_vec3f(bpNf + o0 as usize * 4)
                    let n10_l: rec.Vec3f = codec.read_vec3f(bpNf + o1 as usize * 4)
                    let n01_l: rec.Vec3f = codec.read_vec3f(bpNf + o2 as usize * 4)
                    let n11_l: rec.Vec3f = codec.read_vec3f(bpNf + o3 as usize * 4)
                    let n00_w: rec.Vec3f = linalg_shims.xform_apply_normal(ctm, n00_l)
                    let n01_w: rec.Vec3f = linalg_shims.xform_apply_normal(ctm, n01_l)
                    let n10_w: rec.Vec3f = linalg_shims.xform_apply_normal(ctm, n10_l)
                    let n11_w: rec.Vec3f = linalg_shims.xform_apply_normal(ctm, n11_l)
                    codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_N00, n00_w)
                    codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_N01, n01_w)
                    codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_N10, n10_w)
                    codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_N11, n11_w)
                    mem.store_i32(bpd + layout.BILINEAR_PATCH_DATA_HAS_NORMALS, 1)
                }
                if bpUf != 0 {
                    let u0_o: i64 = i0_64 << 1
                    let u1_o: i64 = i1_64 << 1
                    let u2_o: i64 = i2_64 << 1
                    let u3_o: i64 = i3_64 << 1
                    let uv00_v: rec.Vec2f = codec.read_vec2f(bpUf + u0_o as usize * 4)
                    let uv10_v: rec.Vec2f = codec.read_vec2f(bpUf + u1_o as usize * 4)
                    let uv01_v: rec.Vec2f = codec.read_vec2f(bpUf + u2_o as usize * 4)
                    let uv11_v: rec.Vec2f = codec.read_vec2f(bpUf + u3_o as usize * 4)
                    codec.write_vec2f(bpd + layout.BILINEAR_PATCH_DATA_UV00, uv00_v)
                    codec.write_vec2f(bpd + layout.BILINEAR_PATCH_DATA_UV01, uv01_v)
                    codec.write_vec2f(bpd + layout.BILINEAR_PATCH_DATA_UV10, uv10_v)
                    codec.write_vec2f(bpd + layout.BILINEAR_PATCH_DATA_UV11, uv11_v)
                    mem.store_i32(bpd + layout.BILINEAR_PATCH_DATA_HAS_UV, 1)
                }
                mem.store_usize(bpd + layout.BILINEAR_PATCH_DATA_DISTRIBUTION, distribution)
                mem.fill(shape, 0, bshsz as usize)
                var bl_face: i32 = 0
                if bpFi != 0 {
                    bl_face = mem.load_i32(bpFi + qi as i64 as usize * 4)
                }
                let bl_face_f: f32 = mem.f32_from_bits(bl_face as u32)
                mem.store_i32(shape + layout.PBRT_SHAPE_KIND, 3)
                mem.copy(shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT, ctm, layout.TRANSFORM_SIZE as i64 as usize)
                mem.store_f32(shape + layout.PBRT_SHAPE_P0, bl_face_f)
                mem.store_usize(shape + layout.PBRT_SHAPE_EXTRA, bpd)
                mem.store_i32(shape + layout.PBRT_SHAPE_MAT_ID, mat_id)
                mem.store_i32(shape + layout.PBRT_SHAPE_AREA_LIGHT_ID, -1)
                mem.store_i32(shape + layout.PBRT_SHAPE_REVERSE_ORIENT, bl_f11)
                mem.store_i32(shape + layout.PBRT_SHAPE_SWAPS_HANDEDNESS, bl_swh)
                mem.store_i32(shape + layout.PBRT_SHAPE_INSIDE_MED_ID, imed)
                mem.store_i32(shape + layout.PBRT_SHAPE_OUTSIDE_MED_ID, omed)
                var sid_bl: i32 = 0
                if in_proto {
                    let pid: i32 = scene.proto_add_shape(proto, shape)
                    sid_bl = pid
                } else {
                    let sid: i32 = scene.scene_add_shape(sc, shape)
                    if emissive {
                        attach_emitter(ctx, sid, true)
                        sid_bl = sid
                    } else {
                        sid_bl = sid
                    }
                }
                if sid_bl < 0 {
                    ffi.lml_free(bpd)
                }
            }
        }
        let qi1: i32 = qi + 1
        qi = qi1
    }
}

// Called only on the parser thread. Copy patches before transferring and
// transforming any shared vertex buffers. A quad-only mesh keeps no vertex copy.
fn install_ply(ctx: usize, proto: usize, ctm: usize, mesh: usize, tq: usize, emissive: bool) -> bool {
    let nt3: i32 = mem.load_i32(tq + layout.LML_PLY_TRI_QUAD_MESH_N_TRIANGLES)
    let nq4: i32 = mem.load_i32(tq + layout.LML_PLY_TRI_QUAD_MESH_N_QUADS)
    let nt: i32 = (nt3 as u32 / 3 as u32) as i32
    let nq: i32 = (nq4 as u32 / 4 as u32) as i32
    let flags: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT)
    let swap: i32 = shapes.mat4_swaps_handedness(ctm)
    let bl_flags: i32 = flags ^ swap
    let rev: i32 = bl_flags & 1
    if nq != 0 {
        let mat: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID)
        let in_value: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID)
        let out: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID)
        let nv: i32 = mem.load_i32(tq)
        let p: usize = mem.load_usize(tq + layout.LML_PLY_TRI_QUAD_MESH_POSITIONS)
        let n: usize = mem.load_usize(tq + layout.LML_PLY_TRI_QUAD_MESH_NORMALS)
        let uv: usize = mem.load_usize(tq + layout.LML_PLY_TRI_QUAD_MESH_UV)
        let ii: usize = mem.load_usize(tq + layout.LML_PLY_TRI_QUAD_MESH_QUADS)
        let fi: usize = mem.load_usize(tq + layout.LML_PLY_TRI_QUAD_MESH_FACES)
        let has_fi: bool = fi != 0
        let ids: usize = if has_fi { fi + nt as u32 as i64 as usize * 4 } else { 0 }
        append_patches(ctx, proto, ctm, swap, mat, bl_flags, in_value, out, emissive, nv, p, n, uv, nq, ii, ids, 0)
    }
    let has_t = nt != 0 && take_triangles(mesh, tq)
    if has_t {
        transform_ply_triangles(mesh, ctm, rev)
    }
    ffi.lml_ply_triquad_free(tq)
    return has_t
}

fn transform_ply_triangles(mesh: usize, ctm_m: usize, rev: i32) {
    let pnv: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS)
    let pP_buf: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let pN_buf: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_NORMALS)
    let has_pv0: bool = pnv > 0
    if !(has_pv0 && (pP_buf != 0)) {
        return
    }
    var pi: i32 = 0
    loop {
        let pi64: i64 = pi as i64
        let pv_p: usize = pP_buf + pi64 as usize * layout.VEC3F_SIZE
        let pv0: rec.Vec3f = codec.read_vec3f(pv_p)
        let pvw: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, pv0)
        codec.write_vec3f(pv_p, pvw)
        if pN_buf != 0 {
            let pn_p: usize = pN_buf + pi64 as usize * layout.VEC3F_SIZE
            let pn0: rec.Vec3f = codec.read_vec3f(pn_p)
            let pnw1: rec.Vec3f = linalg_shims.xform_apply_normal(ctm_m, pn0)
            let pnw_neg: rec.Vec3f = linalg_shims.vec3_neg(pnw1)
            let pnw: rec.Vec3f = if rev != 0 { pnw_neg } else { pnw1 }
            codec.write_vec3f(pn_p, pnw)
        }
        let pi1: i32 = pi + 1
        if !(pi1 < pnv) {
            break
        }
        pi = pi1
    }
}

fn curve_lerp3(t: f32, a: rec.Vec3f, b: rec.Vec3f) -> rec.Vec3f {
    let omt: f32 = 1.0 as f32 - t
    let x0: f32 = omt * a.x
    let y0: f32 = omt * a.y
    let z0: f32 = omt * a.z
    let x: f32 = x0 + (t * b.x)
    let y: f32 = y0 + (t * b.y)
    let z: f32 = z0 + (t * b.z)
    let r0: rec.Vec3f = rec.Vec3f { x, y: 0.0, z: 0.0 }
    let r1: rec.Vec3f = vec.with_vec3f_1(r0, y)
    let r2: rec.Vec3f = vec.with_vec3f_2(r1, z)
    return r2
}

fn curve_load_pt(arr: usize, idx: i32) -> rec.Vec3f {
    let px: usize = arr + (idx as i64 * 3) as usize * 4
    let x: f32 = mem.load_f32(px)
    let y: f32 = mem.load_f32(px + 4)
    let z: f32 = mem.load_f32(px + 8)
    let v: rec.Vec3f = linalg_shims.vec3_make(x, y, z)
    return v
}

// Transverse width scale factor under object->render transform M (matches v4 non-uniform scaling).
fn curve_width_scale(ctm_m: usize, tan_obj: rec.Vec3f, is_rib: bool, n_obj: rec.Vec3f) -> f32 {
    if is_rib {
        let wd0: rec.Vec3f = linalg_shims.vec3_cross(tan_obj, n_obj)
        let wdl: f32 = linalg_shims.vec3_len(wd0)
        if wdl > 1e-7 as f32 {
            let wdir: rec.Vec3f = linalg_shims.vec3_scale(wd0, 1.0 as f32 / wdl)
            let mw: rec.Vec3f = linalg_shims.mat4_apply_vec(ctm_m, wdir)
            let mwl: f32 = linalg_shims.vec3_len(mw)
            return mwl
        }
    }
    let tl: f32 = linalg_shims.vec3_len(tan_obj)
    if tl > 1e-7 as f32 {
        let th: rec.Vec3f = linalg_shims.vec3_scale(tan_obj, 1.0 as f32 / tl)
        let fr: rec.Frame = linalg_shims.frame_from_unit_z(th)
        let mu: rec.Vec3f = linalg_shims.mat4_apply_vec(ctm_m, fr.x)
        let mv: rec.Vec3f = linalg_shims.mat4_apply_vec(ctm_m, fr.y)
        let cr: rec.Vec3f = linalg_shims.vec3_cross(mu, mv)
        let area: f32 = linalg_shims.vec3_len(cr)
        let sc: f32 = ffi.sqrt_f32(area)
        return sc
    }
    let ex: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let ey: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let ez: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let cx: rec.Vec3f = linalg_shims.mat4_apply_vec(ctm_m, ex)
    let cy: rec.Vec3f = linalg_shims.mat4_apply_vec(ctm_m, ey)
    let cz: rec.Vec3f = linalg_shims.mat4_apply_vec(ctm_m, ez)
    let lx: f32 = linalg_shims.vec3_len(cx)
    let ly: f32 = linalg_shims.vec3_len(cy)
    let lz: f32 = linalg_shims.vec3_len(cz)
    let sx0: f32 = lx * lx
    let sx1: f32 = sx0 + (ly * ly)
    let sfb: f32 = ffi.sqrt_f32((sx1 + (lz * lz)) * 0.33333334 as f32)
    return sfb
}

// Animated shapes are local. A named instance references geometry that
// the definition has already placed in render space.
fn register_instance(ctx: usize, parent: usize, proto: usize, shape: bool) -> bool {
    let first = mem.stack(layout.TRANSFORM_SIZE, 32)
    let finish = mem.stack(layout.TRANSFORM_SIZE, 32)
    let st = cur_state(ctx)
    let start = st + layout.PBRT_GFX_STATE_TRANSFORM
    let last = st + layout.PBRT_GFX_STATE_END_TRANSFORM
    let moving = shape || animated.differs(start, last)
    if shape {
        render_object_transform(ctx, start, first)
        render_object_transform(ctx, last, finish)
    } else {
        instance_transform(ctx, start, first)
        if moving {
            instance_transform(ctx, last, finish)
        }
    }
    var motion: usize = 0
    if moving {
        let t0 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_TRANSFORM_START_TIME)
        let t1 = mem.load_f32(ctx + layout.PBRT_PARSE_CTX_TRANSFORM_END_TIME)
        motion = ffi.lml_alloc(animated.SIZE as i64)
        if motion != 0 && !animated.init(motion, first, finish, t0, t1) {
            ffi.lml_free(motion)
            motion = 0
        }
    }
    let swaps = shapes.mat4_swaps_handedness(first + layout.TRANSFORM_MATRIX)
    if scene.scene_add_instance_at(mem.load_usize(ctx), parent, proto, first, swaps, motion) < 0 {
        ffi.lml_free(motion)
        return false
    }
    return true
}

// Check complete faces before adding any geometry, including animated instances.
// As in v4, a trailing incomplete face is discarded.
fn validate_mesh_indices(kind: usize, pl: usize, path: usize, lex: usize, length: i64) -> bool {
    let first = mem.load_u8(kind)
    let triangle = first == 116 && ffi.lml_str_eq(kind, mem.literal("trianglemesh")) != 0
    let patch = first == 98 && (ffi.lml_str_eq(kind, mem.literal("bilinearmesh")) != 0 || ffi.lml_str_eq(kind, mem.literal("bilinear")) != 0)
    if !triangle && !patch { return true }
    let arity: i32 = if triangle { 3 } else { 4 }
    let count = mem.stack(4, 4)
    let values = lexer.pl_get_ints(pl, mem.literal("indices"), count)
    let end = mem.load_i32(count) / arity * arity
    if end == 0 || lexer.pl_get_floats(pl, mem.literal("P"), count) == 0 { return true }
    let nv = mem.load_i32(count) / 3
    var i: i32 = 0
    while i < end {
        let index = mem.load_i32(values + i as usize * 4)
        if index as u32 >= nv as u32 {
            let location = mem.stack(8, 8)
            mem.store_usize(location, 0)
            keep_directive_location(location, path, lex, length)
            directive_error(location, kind)
            ffi.lml_free(mem.load_usize(location))
            let buf = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
            ffi.lml_buf_init(buf)
            let prefix = ffi.lml_buf_push_cstr(buf, mem.literal(": vertex index "))
            ffi.lml_fmt_i64(buf, index as i64)
            let middle = ffi.lml_buf_push_cstr(buf, mem.literal(" out of range for "))
            ffi.lml_fmt_i64(buf, nv as i64)
            let suffix = ffi.lml_buf_push_cstr(buf, mem.literal(" vertices\n"))
            let nul = ffi.lml_buf_push_u8(buf, 0)
            let text = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
            args_log.err_value(if (prefix & middle & suffix & nul) != 0 { text } else { mem.literal(": vertex index out of range\n") })
            ffi.lml_buf_free(buf)
            return false
        }
        i = i + 1
    }
    return true
}

fn handle_shape(ctx: usize, shape_type: usize, pl: usize, bad_resource: usize) {
    let ctm = mem.stack(layout.TRANSFORM_SIZE, 32)
    let st = cur_state(ctx)
    let start = st + layout.PBRT_GFX_STATE_TRANSFORM
    if !animated.differs(start, st + layout.PBRT_GFX_STATE_END_TRANSFORM) {
        render_object_transform(ctx, start, ctm)
        handle_shape_at(ctx, shape_type, pl, ctm, bad_resource)
        return
    }

    // Anonymous leaves and their enclosing instances move independently.
    let slot = ctx + layout.PBRT_PARSE_CTX_CURRENT_PROTO
    let parent = mem.load_usize(slot)
    let proto = scene.scene_begin_proto(mem.load_usize(ctx), 0)
    if proto == 0 || !register_instance(ctx, parent, proto, true) {
        return
    }
    mem.store_usize(slot, proto)
    linalg_shims.xform_identity(ctm)
    handle_shape_at(ctx, shape_type, pl, ctm, bad_resource)
    mem.store_usize(slot, parent)
}

fn handle_shape_at(ctx: usize, shape_type: usize, pl: usize, ctm: usize, bad_resource: usize) {
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let shape: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    let tq: usize = mem.stack(layout.LML_PLY_TRI_QUAD_MESH_SIZE, 8)
    let curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let ls_ov: usize = mem.stack(8, 8)
    let ls_onv: usize = mem.stack(4, 4)
    let ls_oi: usize = mem.stack(8, 8)
    let ls_oni: usize = mem.stack(4, 4)
    let arr_cnt: usize = mem.stack(4, 4)
    let disp_el: usize = mem.stack(4, 4)
    let sc: usize = mem.load_usize(ctx)
    let st: usize = cur_state(ctx)
    let ctm_m: usize = ctm + layout.TRANSFORM_MATRIX
    let revp: usize = st + layout.PBRT_GFX_STATE_REVERSE_ORIENTATION
    let imp: usize = st + layout.PBRT_GFX_STATE_INSIDE_MEDIUM
    let omp: usize = st + layout.PBRT_GFX_STATE_OUTSIDE_MEDIUM
    let mat_id: i32 = mem.load_i32(st + layout.PBRT_GFX_STATE_MATERIAL_ID)
    let has_al_st: i32 = mem.load_i32(st + layout.PBRT_GFX_STATE_HAS_AREA_LIGHT)
    let cp_sh: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_PROTO)
    let not_proto_sh: bool = cp_sh == 0
    var is_al_st: bool = false
    if (has_al_st != 0) && not_proto_sh {
        let is_if_sh: bool = cur_state_is_interface_mat(ctx)
        if is_if_sh {
            args_log.warn(mem.literal("Ignoring area light specification for shape with \"interface\" material."))
            is_al_st = false
        } else {
            is_al_st = true
        }
    } else {
        is_al_st = false
    }
    let rev: i32 = mem.load_i32(revp)
    let imed: i32 = mem.load_i32(imp)
    let omed: i32 = mem.load_i32(omp)
    let msz: i64 = layout.PBRT_TRI_MESH_SIZE as i64
    let sc0: u8 = mem.load_u8(shape_type)
    var bsph: bool = false
    var bdsk: bool = false
    match sc0 as i8 {
        99 => {
            let is_cv: i32 = ffi.lml_str_eq(shape_type, mem.literal("curve"))
            if is_cv != 0 {
                let cp_f: usize = lexer.pl_get_floats(pl, mem.literal("P"), arr_cnt)
                let cp_cnt: i32 = mem.load_i32(arr_cnt)
                let has_cp: bool = cp_f != 0
                let n_pts: i32 = cp_cnt / 3
                let deg: i32 = lexer.pl_get_int(pl, mem.literal("degree"), 3)
                let deg_2: bool = deg == 2
                if !(has_cp && (deg_2 || (deg == 3))) {
                    return
                }
                let bas_s: usize = lexer.pl_get_str(pl, mem.literal("basis"), mem.literal("bezier"))
                let is_bsp_i: i32 = ffi.lml_str_eq(bas_s, mem.literal("bspline"))
                let is_bez_i: i32 = ffi.lml_str_eq(bas_s, mem.literal("bezier"))
                let is_bsp: bool = is_bsp_i != 0
                let is_bez: bool = is_bez_i != 0
                let enough_pts: bool = n_pts >= (deg + 1)
                var n_segs: i32 = 0
                var cp_step: i32 = 0
                if is_bsp {
                    let n_segs_bsp: i32 = n_pts - deg
                    if !enough_pts {
                        return
                    }
                    n_segs = n_segs_bsp
                    cp_step = 1
                } else {
                    let pm1: i32 = n_pts - 1
                    let mod_ok: bool = (pm1 % deg) == 0
                    let bez_ok: bool = (is_bez && enough_pts) && mod_ok
                    let n_segs_bez: i32 = pm1 / deg
                    if !bez_ok {
                        return
                    }
                    n_segs = n_segs_bez
                    cp_step = deg
                }
                if !(n_segs > 0) {
                    return
                }
                let ct_s: usize = lexer.pl_get_str(pl, mem.literal("type"), mem.literal("flat"))
                let ct_cyl: i32 = ffi.lml_str_eq(ct_s, mem.literal("cylinder"))
                let ct_rib: i32 = ffi.lml_str_eq(ct_s, mem.literal("ribbon"))
                let bc_cyl: bool = ct_cyl != 0
                let bc_rib: bool = ct_rib != 0
                let ctype: i32 = if bc_rib { 2 } else { bc_cyl as i32 }
                let cnf: usize = lexer.pl_get_floats(pl, mem.literal("N"), arr_cnt)
                let cnc: i32 = mem.load_i32(arr_cnt)
                let need_n_f: i32 = (n_segs + 1) * 3
                let has_cn: bool = cnf != 0
                let ok_cn: bool = has_cn && (cnc >= need_n_f)
                let rib_bad: bool = bc_rib && true
                if rib_bad && !ok_cn {
                    return
                }
                let w_def: f32 = lexer.pl_get_float(pl, mem.literal("width"), 1.0 as f32)
                let w0_raw: f32 = lexer.pl_get_float(pl, mem.literal("width0"), w_def)
                let w1_raw: f32 = lexer.pl_get_float(pl, mem.literal("width1"), w_def)
                let sd0: i32 = lexer.pl_get_int(pl, mem.literal("splitdepth"), 3)
                let sd1: i32 = if sd0 < 0 { 0 } else { sd0 }
                let sd: i32 = if sd1 > 7 { 7 } else { sd1 }
                let nseg_sp: i32 = 1 << sd
                let n_segs_f: f32 = n_segs as f32
                let cvsz: i64 = layout.PBRT_CURVE_SIZE as i64
                var seg: i32 = 0
                while !(seg >= n_segs) {
                    mem.fill(curve, 0, cvsz as usize)
                    let off: i32 = seg * cp_step
                    let off1: i32 = off + 1
                    let off2: i32 = off + 2
                    let off3: i32 = off + 3
                    let ip0: rec.Vec3f = curve_load_pt(cp_f, off)
                    let ip1: rec.Vec3f = curve_load_pt(cp_f, off1)
                    let ip2: rec.Vec3f = curve_load_pt(cp_f, off2)
                    var q0: rec.Vec3f = rec.zero_vec3f()
                    var q1: rec.Vec3f = rec.zero_vec3f()
                    var q2: rec.Vec3f = rec.zero_vec3f()
                    var q3: rec.Vec3f = rec.zero_vec3f()
                    if is_bsp {
                        if deg_2 {
                            let bs_p11: rec.Vec3f = curve_lerp3(0.5 as f32, ip0, ip1)
                            let bs_p22: rec.Vec3f = curve_lerp3(0.5 as f32, ip1, ip2)
                            let bs2_q1: rec.Vec3f = curve_lerp3(0.6666667 as f32, bs_p11, ip1)
                            let bs2_q2: rec.Vec3f = curve_lerp3(0.33333334 as f32, ip1, bs_p22)
                            q0 = bs_p11
                            q1 = bs2_q1
                            q2 = bs2_q2
                            q3 = bs_p22
                        } else {
                            let ip3_s: rec.Vec3f = curve_load_pt(cp_f, off3)
                            let p122: rec.Vec3f = curve_lerp3(0.6666667 as f32, ip0, ip1)
                            let p223: rec.Vec3f = curve_lerp3(0.33333334 as f32, ip1, ip2)
                            let p233: rec.Vec3f = curve_lerp3(0.6666667 as f32, ip1, ip2)
                            let p334: rec.Vec3f = curve_lerp3(0.33333334 as f32, ip2, ip3_s)
                            let p222: rec.Vec3f = curve_lerp3(0.5 as f32, p122, p223)
                            let p333: rec.Vec3f = curve_lerp3(0.5 as f32, p233, p334)
                            q0 = p222
                            q1 = p223
                            q2 = p233
                            q3 = p333
                        }
                    } else {
                        if deg_2 {
                            let eb_q1: rec.Vec3f = curve_lerp3(0.6666667 as f32, ip0, ip1)
                            let eb_q2: rec.Vec3f = curve_lerp3(0.33333334 as f32, ip1, ip2)
                            q0 = ip0
                            q1 = eb_q1
                            q2 = eb_q2
                            q3 = ip2
                        } else {
                            let ip3_b: rec.Vec3f = curve_load_pt(cp_f, off3)
                            q0 = ip0
                            q1 = ip1
                            q2 = ip2
                            q3 = ip3_b
                        }
                    }
                    let p0w: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, q0)
                    let p1w: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, q1)
                    let p2w: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, q2)
                    let p3w: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, q3)
                    let cf0: usize = curve + layout.PBRT_CURVE_CP0
                    let cf1: usize = curve + layout.PBRT_CURVE_CP1
                    let cf2: usize = curve + layout.PBRT_CURVE_CP2
                    let cf3: usize = curve + layout.PBRT_CURVE_CP3
                    let cf4: usize = curve + layout.PBRT_CURVE_W0
                    let cf5: usize = curve + layout.PBRT_CURVE_W1
                    let cf6: usize = curve + layout.PBRT_CURVE_U_MIN
                    let cf7: usize = curve + layout.PBRT_CURVE_U_MAX
                    let cf15: usize = curve + layout.PBRT_CURVE_REVERSE_ORIENT
                    codec.write_vec3f(cf0, p0w)
                    codec.write_vec3f(cf1, p1w)
                    codec.write_vec3f(cf2, p2w)
                    codec.write_vec3f(cf3, p3w)
                    mem.store_i32(curve + layout.PBRT_CURVE_CURVE_TYPE, ctype)
                    mem.store_i32(curve + layout.PBRT_CURVE_MAT_ID, mat_id)
                    mem.store_i32(curve + layout.PBRT_CURVE_AREA_LIGHT_ID, -1)
                    mem.store_i32(cf15, rev)
                    mem.store_i32(curve + layout.PBRT_CURVE_INSIDE_MED_ID, imed)
                    mem.store_i32(curve + layout.PBRT_CURVE_OUTSIDE_MED_ID, omed)
                    var rn0: rec.Vec3f = rec.zero_vec3f()
                    var rn1: rec.Vec3f = rec.zero_vec3f()
                    if bc_rib {
                        let seg1_rn: i32 = seg + 1
                        let nv0l: rec.Vec3f = curve_load_pt(cnf, seg)
                        let nv1l: rec.Vec3f = curve_load_pt(cnf, seg1_rn)
                        let nv0w0: rec.Vec3f = linalg_shims.xform_apply_normal(ctm, nv0l)
                        let nv1w0: rec.Vec3f = linalg_shims.xform_apply_normal(ctm, nv1l)
                        let nv0w: rec.Vec3f = linalg_shims.vec3_normalize(nv0w0)
                        let nv1w: rec.Vec3f = linalg_shims.vec3_normalize(nv1w0)
                        let nang: f32 = linalg_shims.angle_between_unit_vectors_rad(nv0w, nv1w)
                        let snang: f32 = ffi.lml_sinf(nang)
                        let snz: bool = snang == 0.0 as f32
                        let inv_sn: f32 = if snz { 0.0 as f32 } else { 1.0 as f32 / snang }
                        codec.write_vec3f(curve + layout.PBRT_CURVE_N0, nv0w)
                        codec.write_vec3f(curve + layout.PBRT_CURVE_N1, nv1w)
                        mem.store_f32(curve + layout.PBRT_CURVE_NORM_ANGLE, nang)
                        mem.store_f32(curve + layout.PBRT_CURVE_INV_SIN_NORM_ANGLE, inv_sn)
                        rn0 = nv0l
                        rn1 = nv1l
                    } else {
                        rn0 = rec.zero_vec3f()
                        rn1 = rec.zero_vec3f()
                    }
                    let seg1: i32 = seg + 1
                    let u0: f32 = seg as f32 / n_segs_f
                    let u1: f32 = seg1 as f32 / n_segs_f
                    let omu0: f32 = 1.0 as f32 - u0
                    let omu1: f32 = 1.0 as f32 - u1
                    let sw0_a: f32 = omu0 * w0_raw
                    let sw0_obj: f32 = sw0_a + (u0 * w1_raw)
                    let sw1_a: f32 = omu1 * w0_raw
                    let sw1_obj: f32 = sw1_a + (u1 * w1_raw)
                    let t_chord: rec.Vec3f = linalg_shims.vec3_sub(q3, q0)
                    let t0_raw: rec.Vec3f = linalg_shims.vec3_sub(q1, q0)
                    let t0_l: f32 = linalg_shims.vec3_len(t0_raw)
                    let tan0: rec.Vec3f = if t0_l > 1e-7 as f32 { t0_raw } else { t_chord }
                    let t1_raw: rec.Vec3f = linalg_shims.vec3_sub(q3, q2)
                    let t1_l: f32 = linalg_shims.vec3_len(t1_raw)
                    let tan1: rec.Vec3f = if t1_l > 1e-7 as f32 { t1_raw } else { t_chord }
                    let ws0: f32 = curve_width_scale(ctm_m, tan0, bc_rib, rn0)
                    let ws1: f32 = curve_width_scale(ctm_m, tan1, bc_rib, rn1)
                    let w0_w: f32 = sw0_obj * ws0
                    let w1_w: f32 = sw1_obj * ws1
                    mem.store_f32(cf4, w0_w)
                    mem.store_f32(cf5, w1_w)
                    if is_al_st {
                        tessellate_curve_area_light(ctx, curve, nseg_sp)
                    } else {
                        mem.store_usize(curve + layout.PBRT_CURVE_TRANSFORM, ctm)
                        codec.write_vec3f(cf0, q0)
                        codec.write_vec3f(cf1, q1)
                        codec.write_vec3f(cf2, q2)
                        codec.write_vec3f(cf3, q3)
                        mem.store_f32(cf4, sw0_obj)
                        mem.store_f32(cf5, sw1_obj)
                        let swap_cv: i32 = shapes.mat4_swaps_handedness(ctm_m)
                        mem.store_i32(cf15, rev ^ swap_cv)
                        if bc_rib {
                            let obj_n0: rec.Vec3f = linalg_shims.vec3_normalize(rn0)
                            let obj_n1: rec.Vec3f = linalg_shims.vec3_normalize(rn1)
                            let obj_angle: f32 = linalg_shims.angle_between_unit_vectors_rad(obj_n0, obj_n1)
                            let obj_sin: f32 = ffi.lml_sinf(obj_angle)
                            let obj_zero: bool = obj_sin == 0.0 as f32
                            let obj_is: f32 = if obj_zero { 0.0 as f32 } else { 1.0 as f32 / obj_sin }
                            codec.write_vec3f(curve + layout.PBRT_CURVE_N0, obj_n0)
                            codec.write_vec3f(curve + layout.PBRT_CURVE_N1, obj_n1)
                            mem.store_f32(curve + layout.PBRT_CURVE_NORM_ANGLE, obj_angle)
                            mem.store_f32(curve + layout.PBRT_CURVE_INV_SIN_NORM_ANGLE, obj_is)
                        }
                        mem.store_f32(cf6, 0.0 as f32)
                        mem.store_f32(cf7, 1.0 as f32)
                        add_curve_target(ctx, curve, sd)
                    }
                    seg = seg1
                }
                return
            }
            let is_cyl: i32 = ffi.lml_str_eq(shape_type, mem.literal("cylinder"))
            if is_cyl == 0 {
                return
            }
            bsph = false
            bdsk = false
        }
        112 => {
            let is_ply: i32 = ffi.lml_str_eq(shape_type, mem.literal("plymesh"))
            if is_ply == 0 {
                return
            }
            mem.fill(mesh, 0, msz as usize)
            let fn_value: usize = lexer.pl_get_str(pl, mem.literal("filename"), 0)
            if fn_value == 0 || mem.load_u8(fn_value) == 0 {
                mem.store_usize(bad_resource, mem.literal("<missing filename>"))
                return
            }
            let cdir: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
            let full: usize = resolve_input(cdir, fn_value)
            if full == 0 {
                mem.store_usize(bad_resource, fn_value)
                return
            }
            if !is_al_st {
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID, mat_id)
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE, -1)
                let dp_swh: i32 = shapes.mat4_swaps_handedness(ctm_m)
                let dply_f8: i32 = pack_mesh_flags(ctx, pl, rev ^ dp_swh)
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT, dply_f8)
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID, imed)
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID, omed)
                let mid_dply: i32 = add_mesh_target(ctx, mesh)
                if mid_dply >= 0 {
                    let dp_dtid: i32 = lookup_shape_disp(ctx, pl, disp_el)
                    let dp_has_d: bool = dp_dtid >= 0
                    let dp_skip_xf: i32 = dp_has_d as i32
                    let dp_rev_b: i32 = rev << 1
                    let pq_ok: i32 = ply_queue_push(ctx, full, ctm, cp_sh, mid_dply, dp_skip_xf | dp_rev_b)
                    if pq_ok != 0 {
                        if !dp_has_d {
                            return
                        }
                        let dp_el: f32 = mem.load_f32(disp_el)
                        let dp_dq_ok: i32 = disp_queue_push(ctx, cp_sh, mid_dply, dp_dtid, dp_el, 1, ctm)
                        if dp_dq_ok != 0 {
                            return
                        }
                        let pq_arr_r: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_PLY_QUEUE)
                        let pq_cnt_r: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_PLY)
                        let pq_sxp: usize = pq_arr_r + (pq_cnt_r - 1) as i64 as usize * layout.DEFERRED_PLY_SIZE + layout.DEFERRED_PLY_FLAGS
                        mem.store_i32(pq_sxp, dp_rev_b)
                        return
                    }
                }
                ffi.lml_free(full)
                mem.store_usize(bad_resource, fn_value)
                return
            }
            let sp_dtid: i32 = lookup_shape_disp(ctx, pl, disp_el)
            let sp_has_d: bool = sp_dtid >= 0
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID, mat_id)
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE, -1)
            let sp_swh: i32 = shapes.mat4_swaps_handedness(ctm_m)
            let ply_f8: i32 = pack_mesh_flags(ctx, pl, rev ^ sp_swh)
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT, ply_f8)
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID, imed)
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID, omed)
            if sp_has_d {
                let loaded = read_displaced_ply(full, mesh)
                ffi.lml_free(full)
                if !loaded {
                    mem.store_usize(bad_resource, fn_value)
                    return
                }
            } else {
                let valid = read_ply_faces(full, tq, false)
                ffi.lml_free(full)
                if !valid {
                    mem.store_usize(bad_resource, fn_value)
                    return
                }
                let sp_tri: bool = install_ply(ctx, 0, ctm, mesh, tq, true)
                if !sp_tri {
                    return
                }
            }
            let mid_ply: i32 = add_mesh_target(ctx, mesh)
            if !(mid_ply >= 0) {
                let pP_buf: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
                let pN_buf: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_NORMALS)
                let pUV_buf: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_UV)
                let pI_buf: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
                ffi.lml_free(pP_buf)
                ffi.lml_free(pN_buf)
                ffi.lml_free(pUV_buf)
                ffi.lml_free(pI_buf)
                mem.store_usize(bad_resource, fn_value)
                return
            }
            set_face_map_flag(mesh_at(sc, cp_sh, mid_ply), shapes_ext.tri_has_faces(mesh))
            maybe_attach_area_light(ctx, mid_ply)
            if !sp_has_d {
                return
            }
            let sp_el: f32 = mem.load_f32(disp_el)
            let sp_dq_ok: i32 = disp_queue_push(ctx, cp_sh, mid_ply, sp_dtid, sp_el, 1, ctm)
            if sp_dq_ok != 0 {
                return
            }
            let sp_marr: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
            shapes_ext.displace_mesh(sp_marr + mid_ply as i64 as usize * layout.PBRT_TRI_MESH_SIZE, ctm, 0, 0, -1, 0.0 as f32)
            return
        }
        116 => {
            let is_tm: i32 = ffi.lml_str_eq(shape_type, mem.literal("trianglemesh"))
            if is_tm == 0 {
                return
            }
            mem.fill(mesh, 0, msz as usize)
            let Pf: usize = lexer.pl_get_floats(pl, mem.literal("P"), arr_cnt)
            let Pcnt: i32 = mem.load_i32(arr_cnt)
            let Ii: usize = lexer.pl_get_ints(pl, mem.literal("indices"), arr_cnt)
            let Icnt: i32 = mem.load_i32(arr_cnt)
            // Triangle::Create supplies indices only for a single triangle.
            let implicit = Pcnt == 9 && Icnt == 0
            if Pf == 0 || (Ii == 0 && !implicit) {
                return
            }
            let n_verts: i32 = Pcnt / 3
            let n_tris: i32 = if implicit { 1 } else { Icnt / 3 }
            let ok_v: bool = n_verts > 0
            if !(ok_v && (n_tris > 0)) {
                return
            }
            let nv64: i64 = n_verts as i64
            let p_bytes: i64 = nv64 * layout.VEC3F_SIZE as i64
            let dstP: usize = ffi.lml_alloc_zero_with_hugepage_hint(p_bytes)
            if dstP == 0 {
                return
            }
            var vi: i32 = 0
            loop {
                let vi64: i64 = vi as i64
                let v3: i64 = vi64 * 3
                let v3_1: i64 = v3 + 1
                let v3_2: i64 = v3 + 2
                let vx: f32 = mem.load_f32(Pf + v3 as usize * 4)
                let vy: f32 = mem.load_f32(Pf + v3_1 as usize * 4)
                let vz: f32 = mem.load_f32(Pf + v3_2 as usize * 4)
                let ploc: rec.Vec3f = linalg_shims.vec3_make(vx, vy, vz)
                let pw: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, ploc)
                codec.write_vec3f(dstP + vi64 as usize * layout.VEC3F_SIZE, pw)
                let vi1: i32 = vi + 1
                if !(vi1 < n_verts) {
                    break
                }
                vi = vi1
            }
            let Nf: usize = lexer.pl_get_floats(pl, mem.literal("N"), arr_cnt)
            let Ncnt: i32 = mem.load_i32(arr_cnt)
            let has_N: bool = Nf != 0
            var dstN: usize = 0
            if has_N && (Ncnt >= (n_verts * 3)) {
                let dstN0: usize = ffi.lml_alloc_zero_with_hugepage_hint(p_bytes)
                if dstN0 == 0 {
                    ffi.lml_free(dstP)
                    return
                }
                var ni: i32 = 0
                loop {
                    let ni64: i64 = ni as i64
                    let n3: i64 = ni64 * 3
                    let n3_1: i64 = n3 + 1
                    let n3_2: i64 = n3 + 2
                    let nx: f32 = mem.load_f32(Nf + n3 as usize * 4)
                    let ny: f32 = mem.load_f32(Nf + n3_1 as usize * 4)
                    let nz: f32 = mem.load_f32(Nf + n3_2 as usize * 4)
                    let nloc: rec.Vec3f = linalg_shims.vec3_make(nx, ny, nz)
                    let nw1: rec.Vec3f = linalg_shims.xform_apply_normal(ctm, nloc)
                    let nw_neg: rec.Vec3f = linalg_shims.vec3_neg(nw1)
                    let nw: rec.Vec3f = if rev != 0 { nw_neg } else { nw1 }
                    codec.write_vec3f(dstN0 + ni64 as usize * layout.VEC3F_SIZE, nw)
                    let ni1: i32 = ni + 1
                    if ni1 < n_verts {
                        ni = ni1
                        continue
                    }
                    dstN = dstN0
                    break
                }
            } else {
                dstN = 0
            }
            let UVf0: usize = lexer.pl_get_floats(pl, mem.literal("uv"), arr_cnt)
            let UVcnt0: i32 = mem.load_i32(arr_cnt)
            var UVf: usize = 0
            var UVcnt: i32 = 0
            if UVf0 != 0 {
                UVf = UVf0
                UVcnt = UVcnt0
            } else {
                let STf: usize = lexer.pl_get_floats(pl, mem.literal("st"), arr_cnt)
                let STcnt: i32 = mem.load_i32(arr_cnt)
                UVf = STf
                UVcnt = STcnt
            }
            let has_UV: bool = UVf != 0
            var dstUV: usize = 0
            if has_UV && (UVcnt >= (n_verts << 1)) {
                let uv_bytes: i64 = nv64 * layout.VEC2F_SIZE as i64
                let dstUV0: usize = ffi.lml_alloc_zero_with_hugepage_hint(uv_bytes)
                if dstUV0 == 0 {
                    ffi.lml_free(dstP)
                    ffi.lml_free(dstN)
                    return
                }
                mem.copy(dstUV0, UVf, uv_bytes as usize)
                dstUV = dstUV0
            } else {
                dstUV = 0
            }
            let nt3: i32 = n_tris * 3
            // Keep malformed optional lists on the ordinary (unmapped) mesh path.
            let ids = lexer.pl_get_ints(pl, mem.literal("faceIndices"), arr_cnt)
            let mapped = ids != 0 && mem.load_i32(arr_cnt) == n_tris
            let extra: i64 = if mapped { n_tris as i64 } else { 0 }
            let dstI: usize = ffi.lml_alloc_zero_with_hugepage_hint((nt3 as i64 + extra) << 2)
            if dstI == 0 {
                ffi.lml_free(dstP)
                ffi.lml_free(dstN)
                ffi.lml_free(dstUV)
                return
            }
            // validate_mesh_indices checked the complete faces before allocation.
            if implicit {
                mem.store_i32(dstI, 0)
                mem.store_i32(dstI + 4, 1)
                mem.store_i32(dstI + 8, 2)
            } else {
                mem.copy(dstI, Ii, nt3 as usize * 4)
            }
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS, n_verts)
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS, n_tris)
            mem.store_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS, dstP)
            mem.store_usize(mesh + layout.PBRT_TRI_MESH_NORMALS, dstN)
            mem.store_usize(mesh + layout.PBRT_TRI_MESH_UV, dstUV)
            mem.store_usize(mesh + layout.PBRT_TRI_MESH_INDICES, dstI)
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID, mat_id)
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE, -1)
            let tm_swh: i32 = shapes.mat4_swaps_handedness(ctm_m)
            let tm_f8: i32 = pack_mesh_flags(ctx, pl, rev ^ tm_swh)
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT, tm_f8)
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID, imed)
            mem.store_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID, omed)
            let mid_tm: i32 = add_mesh_target(ctx, mesh)
            if mid_tm >= 0 {
                if mapped {
                    mem.copy(dstI + nt3 as usize * 4, ids, extra as usize * 4)
                    set_face_map_flag(mesh_at(sc, cp_sh, mid_tm), true)
                }
                maybe_attach_area_light(ctx, mid_tm)
                if dstUV == 0 {
                    return
                }
                let tm_dtid: i32 = lookup_shape_disp(ctx, pl, disp_el)
                if !(tm_dtid >= 0) {
                    return
                }
                let tm_el: f32 = mem.load_f32(disp_el)
                disp_queue_push(ctx, cp_sh, mid_tm, tm_dtid, tm_el, 0, 0)
                return
            }
            ffi.lml_free(dstP)
            ffi.lml_free(dstN)
            ffi.lml_free(dstUV)
            ffi.lml_free(dstI)
            return
        }
        115 => {
            let is_sph: i32 = ffi.lml_str_eq(shape_type, mem.literal("sphere"))
            if is_sph == 0 {
                return
            }
            bsph = true
            bdsk = false
        }
        100 => {
            let is_dsk: i32 = ffi.lml_str_eq(shape_type, mem.literal("disk"))
            if is_dsk == 0 {
                return
            }
            bsph = false
            bdsk = true
        }
        98 => {
            let is_blm: i32 = ffi.lml_str_eq(shape_type, mem.literal("bilinearmesh"))
            let is_bl0: i32 = ffi.lml_str_eq(shape_type, mem.literal("bilinear"))
            if !((is_blm | is_bl0) != 0) {
                return
            }
            let bpPf: usize = lexer.pl_get_floats(pl, mem.literal("P"), arr_cnt)
            let bpPc: i32 = mem.load_i32(arr_cnt)
            if bpPf == 0 {
                return
            }
            let bl_nv: i32 = bpPc / 3
            if !(bl_nv >= 4) {
                return
            }
            let bpIi0: usize = lexer.pl_get_ints(pl, mem.literal("indices"), arr_cnt)
            let bpIc: i32 = mem.load_i32(arr_cnt)
            var bl_nq: i32 = 0
            var bpIi: usize = 0
            if bpIi0 != 0 {
                let nq0: i32 = bpIc / 4
                if !(nq0 > 0) {
                    return
                }
                bl_nq = nq0
                bpIi = bpIi0
            } else {
                if bl_nv != 4 {
                    return
                }
                bl_nq = 1
                bpIi = 0
            }
            let bpNf0: usize = lexer.pl_get_floats(pl, mem.literal("N"), arr_cnt)
            let bpNc: i32 = mem.load_i32(arr_cnt)
            let has_bpN0: bool = bpNf0 != 0
            let bpNf: usize = if has_bpN0 && (bpNc >= (bl_nv * 3)) { bpNf0 } else { 0 }
            let bpUf0: usize = lexer.pl_get_floats(pl, mem.literal("uv"), arr_cnt)
            let bpUc0: i32 = mem.load_i32(arr_cnt)
            var bpUf_raw: usize = 0
            var bpUc: i32 = 0
            if bpUf0 != 0 {
                bpUf_raw = bpUf0
                bpUc = bpUc0
            } else {
                let bpSTf: usize = lexer.pl_get_floats(pl, mem.literal("st"), arr_cnt)
                let bpSTc: i32 = mem.load_i32(arr_cnt)
                bpUf_raw = bpSTf
                bpUc = bpSTc
            }
            let has_buv: bool = bpUf_raw != 0
            let bpUf: usize = if has_buv && (bpUc >= (bl_nv << 1)) { bpUf_raw } else { 0 }
            let bl_swh: i32 = shapes.mat4_swaps_handedness(ctm_m)
            let bpFi0: usize = lexer.pl_get_ints(pl, mem.literal("faceIndices"), arr_cnt)
            let bpFc: i32 = mem.load_i32(arr_cnt)
            let has_bfi: bool = bpFi0 != 0
            let bpFi: usize = if has_bfi && (bpFc == bl_nq) { bpFi0 } else { 0 }
            let bl_f11: i32 = pack_mesh_flags(ctx, pl, rev)
            var distribution: usize = 0
            if bpUf == 0 {
                let filename = lexer.pl_get_str(pl, mem.literal("emissionfilename"), 0)
                if filename != 0 && mem.load_u8(filename) != 0 {
                    distribution = read_patch_distribution(ctx, filename)
                    if distribution == 0 {
                        mem.store_usize(bad_resource, filename)
                        return
                    }
                }
            }
            append_patches(ctx, cp_sh, ctm, bl_swh, mat_id, bl_f11, imed, omed, is_al_st, bl_nv, bpPf, bpNf, bpUf, bl_nq, bpIi, bpFi, distribution)
            return
        }
        108 => {
            let is_ls: i32 = ffi.lml_str_eq(shape_type, mem.literal("loopsubdiv"))
            if is_ls == 0 {
                return
            }
            let lsPf: usize = lexer.pl_get_floats(pl, mem.literal("P"), arr_cnt)
            let lsPc: i32 = mem.load_i32(arr_cnt)
            let lsIi: usize = lexer.pl_get_ints(pl, mem.literal("indices"), arr_cnt)
            let lsIc: i32 = mem.load_i32(arr_cnt)
            let no_lsP: bool = lsPf == 0
            if no_lsP || (lsIi == 0) {
                return
            }
            let ls_nv: i32 = lsPc / 3
            let ok_lsv: bool = ls_nv > 0
            if !(ok_lsv && (lsIc >= 3)) {
                return
            }
            var lki: i32 = 0
            var exit_ls_val_idx: i32 = 0
            loop {
                if lki >= lsIc {
                    exit_ls_val_idx = 0
                    break
                }
                let lk_v: i32 = mem.load_i32(lsIi + lki as i64 as usize * 4)
                if !(lk_v as u32 < ls_nv as u32) {
                    exit_ls_val_idx = 1
                    break
                }
                let lki1: i32 = lki + 1
                lki = lki1
            }
            if exit_ls_val_idx != 0 {
                return
            }
            let ls_lv: i32 = lexer.pl_get_int(pl, mem.literal("levels"), 3)
            mem.store_usize(ls_ov, 0)
            mem.store_i32(ls_onv, 0)
            mem.store_usize(ls_oi, 0)
            mem.store_i32(ls_oni, 0)
            shapes_ext.loopsubdiv_build(lsPf, ls_nv, lsIi, lsIc, ls_lv, ls_ov, ls_onv, ls_oi, ls_oni)
            let ov_p: usize = mem.load_usize(ls_ov)
            let onv: i32 = mem.load_i32(ls_onv)
            let oi_p: usize = mem.load_usize(ls_oi)
            let oni: i32 = mem.load_i32(ls_oni)
            let ont: i32 = oni / 3
            let ok_ov0: bool = onv > 0
            let ok_ot0: bool = ont > 0
            let ok_ovp: bool = ov_p != 0
            let ok_oip: bool = oi_p != 0
            let ok_out0: bool = ok_ov0 && ok_ot0
            if ok_out0 && (ok_ovp && ok_oip) {
                let on_p: usize = shapes_ext.loopsubdiv_normals(ov_p, onv, oi_p, oni, ls_nv)
                let ls_swh: i32 = shapes.mat4_swaps_handedness(ctm_m)
                let ls_rev: i32 = rev ^ ls_swh
                let ls_neg_n: bool = rev != 0
                let ls_has_n: bool = on_p != 0
                var lvi: i32 = 0
                loop {
                    let lvi64: i64 = lvi as i64
                    let lvp: usize = ov_p + lvi64 as usize * layout.VEC3F_SIZE
                    let lv0: rec.Vec3f = codec.read_vec3f(lvp)
                    let lvw: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, lv0)
                    codec.write_vec3f(lvp, lvw)
                    if ls_has_n {
                        let lnp: usize = on_p + lvi64 as usize * layout.VEC3F_SIZE
                        let ln0: rec.Vec3f = codec.read_vec3f(lnp)
                        let lnw0: rec.Vec3f = linalg_shims.xform_apply_normal(ctm, ln0)
                        let lnw_neg: rec.Vec3f = linalg_shims.vec3_neg(lnw0)
                        let lnw: rec.Vec3f = if ls_neg_n { lnw_neg } else { lnw0 }
                        codec.write_vec3f(lnp, lnw)
                    }
                    let lvi1: i32 = lvi + 1
                    if !(lvi1 < onv) {
                        break
                    }
                    lvi = lvi1
                }
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS, onv)
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS, ont)
                mem.store_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS, ov_p)
                mem.store_usize(mesh + layout.PBRT_TRI_MESH_NORMALS, on_p)
                mem.store_usize(mesh + layout.PBRT_TRI_MESH_UV, 0)
                mem.store_usize(mesh + layout.PBRT_TRI_MESH_INDICES, oi_p)
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID, mat_id)
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE, -1)
                let ls_f8: i32 = pack_mesh_flags(ctx, pl, ls_rev)
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT, ls_f8)
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID, imed)
                mem.store_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID, omed)
                let mid_ls: i32 = add_mesh_target(ctx, mesh)
                if mid_ls >= 0 {
                    maybe_attach_area_light(ctx, mid_ls)
                    return
                }
                ffi.lml_free(on_p)
            }
            ffi.lml_free(ov_p)
            ffi.lml_free(oi_p)
            return
        }
        _ => {
            return
        }
    }
    mem.fill(shape, 0, layout.PBRT_SHAPE_SIZE as i64 as usize)
    let sf0: usize = shape + layout.PBRT_SHAPE_KIND
    let sf3: usize = shape + layout.PBRT_SHAPE_P1
    let sf4: usize = shape + layout.PBRT_SHAPE_P2
    let sf6: usize = shape + layout.PBRT_SHAPE_P4
    let sf7: usize = shape + layout.PBRT_SHAPE_P5
    let sf11: usize = shape + layout.PBRT_SHAPE_REVERSE_ORIENT
    mem.copy(shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT, ctm, layout.TRANSFORM_SIZE as i64 as usize)
    let sw_h: i32 = shapes.mat4_swaps_handedness(ctm_m)
    mem.store_i32(shape + layout.PBRT_SHAPE_MAT_ID, mat_id)
    mem.store_i32(shape + layout.PBRT_SHAPE_AREA_LIGHT_ID, -1)
    mem.store_i32(sf11, rev)
    mem.store_i32(shape + layout.PBRT_SHAPE_SWAPS_HANDEDNESS, sw_h)
    mem.store_i32(shape + layout.PBRT_SHAPE_INSIDE_MED_ID, imed)
    mem.store_i32(shape + layout.PBRT_SHAPE_OUTSIDE_MED_ID, omed)
    let qrad: f32 = lexer.pl_get_float(pl, mem.literal("radius"), 1.0 as f32)
    let pm_deg: f32 = lexer.pl_get_float(pl, mem.literal("phimax"), 360.0 as f32)
    let pm_cl: f32 = float_bits.clampf(pm_deg, 0.0 as f32, 360.0 as f32)
    let pm_rad: f32 = pm_cl * 0.017453292 as f32
    mem.store_f32(shape + layout.PBRT_SHAPE_P0, qrad)
    mem.store_f32(shape + layout.PBRT_SHAPE_P3, pm_rad)
    if bsph {
        mem.store_i32(sf0, 0)
        let nqrad: f32 = -qrad
        let sz0_r: f32 = lexer.pl_get_float(pl, mem.literal("zmin"), nqrad)
        let sz1_r: f32 = lexer.pl_get_float(pl, mem.literal("zmax"), qrad)
        let sz_sw: bool = sz0_r > sz1_r
        let sz0_m: f32 = if sz_sw { sz1_r } else { sz0_r }
        let sz1_m: f32 = if sz_sw { sz0_r } else { sz1_r }
        let sz0: f32 = float_bits.clampf(sz0_m, nqrad, qrad)
        let sz1: f32 = float_bits.clampf(sz1_m, nqrad, qrad)
        let qrad_nz: bool = qrad < 0.0 as f32 || qrad > 0.0 as f32
        let ct0_0: f32 = sz0 / qrad
        let ct1_0: f32 = sz1 / qrad
        let ct0: f32 = if qrad_nz { ct0_0 } else { -1.0 as f32 }
        let ct1: f32 = if qrad_nz { ct1_0 } else { 1.0 as f32 }
        let tz0: f32 = float_bits.safe_acosf(ct0)
        let tz1: f32 = float_bits.safe_acosf(ct1)
        mem.store_f32(sf3, sz0)
        mem.store_f32(sf4, sz1)
        mem.store_f32(sf6, tz0)
        mem.store_f32(sf7, tz1)
    } else {
        if bdsk {
            mem.store_i32(sf0, 1)
            let dht: f32 = lexer.pl_get_float(pl, mem.literal("height"), 0.0 as f32)
            let dir: f32 = lexer.pl_get_float(pl, mem.literal("innerradius"), 0.0 as f32)
            mem.store_f32(sf3, dht)
            mem.store_f32(sf4, dir)
        } else {
            mem.store_i32(sf0, 2)
            let cz0: f32 = lexer.pl_get_float(pl, mem.literal("zmin"), -1.0 as f32)
            let cz1: f32 = lexer.pl_get_float(pl, mem.literal("zmax"), 1.0 as f32)
            mem.store_f32(sf3, cz0)
            mem.store_f32(sf4, cz1)
        }
    }
    let q_mflags: i32 = pack_mesh_flags(ctx, pl, rev)
    mem.store_i32(sf11, q_mflags)
    let sid_q: i32 = add_shape_target(ctx, shape)
    attach_emitter(ctx, sid_q, true)
}

// CloudMedium takes no preset, extinction scale, or emission.
fn cloud_key(pl: usize, name: usize, kind: i32, decl: usize) -> bool {
    if kind == 0 {
        let base = ffi.lml_str_eq(name, mem.literal("density")) != 0 || ffi.lml_str_eq(name, mem.literal("g")) != 0
        return base || ffi.lml_str_eq(name, mem.literal("wispiness")) != 0 || ffi.lml_str_eq(name, mem.literal("frequency")) != 0
    }
    if kind == 3 {
        return ffi.lml_str_eq(name, mem.literal("type")) != 0
    }
    if kind == 4 || kind == 8 || kind == 9 {
        if ffi.lml_str_eq(name, mem.literal("sigma_a")) == 0 && ffi.lml_str_eq(name, mem.literal("sigma_s")) == 0 {
            return false
        }
        // The last spectrum shadows only earlier declarations of its own type.
        let last = lexer.pl_find(pl, name)
        return last != 0 && mem.load_i32(last + layout.PBRT_PARAM_TYPE_KIND) == kind
    }
    if kind == 5 {
        // Points, vectors and normals share kind 5.
        var token = decl
        while mem.load_u8(token) != 0 && mem.load_u8(token) <= 32 {
            token = token + 1
        }
        return mem.load_u8(token) == 112 && (ffi.lml_str_eq(name, mem.literal("p0")) != 0 || ffi.lml_str_eq(name, mem.literal("p1")) != 0)
    }
    return false
}

// The packed parameter list does not retain source locations. Walk only
// the declarations of a cloud, using a separate cursor so the caller's
// lookahead token survives. The last unused parameter is diagnosed first.
fn validate_cloud_params(pl: usize, path: usize, source: usize, start: i64) -> bool {
    let kind = lexer.pl_get_str(pl, mem.literal("type"), mem.literal("homogeneous"))
    if ffi.lml_str_eq(kind, mem.literal("cloud")) == 0 {
        return true
    }
    let lex = mem.stack(layout.PBRT_LEX_SIZE, 8)
    let end = mem.load_i64(source + layout.PBRT_LEX_POSITION)
    lexer.lex_init(lex, mem.load_usize(source + layout.PBRT_LEX_BUFFER), end)
    mem.store_i64(lex + layout.PBRT_LEX_POSITION, start)
    let n = mem.load_i32(pl + layout.PBRT_PARAM_LIST_COUNT)
    let params = mem.load_usize(pl + layout.PBRT_PARAM_LIST_PARAMS)
    var bad: usize = 0
    var where: i64 = 0
    var i: i32 = 0
    while i < n && lexer.lex_peek(lex) == 2 {
        let param = params + i as usize * layout.PBRT_PARAM_SIZE
        let name = mem.load_usize(param + layout.PBRT_PARAM_NAME)
        let tag = mem.load_i32(param + layout.PBRT_PARAM_TYPE_KIND)
        if !cloud_key(pl, name, tag, lexer.lex_str(lex)) {
            bad = name
            where = mem.load_i64(lex + layout.PBRT_LEX_POSITION) - mem.load_i32(lex + layout.PBRT_LEX_PEEK_LENGTH) as i64 - 2
        }
        lexer.lex_consume(lex)
        let value = lexer.lex_peek(lex)
        lexer.lex_consume(lex)
        if value == 3 {
            loop {
                let item = lexer.lex_peek(lex)
                lexer.lex_consume(lex)
                if item == 4 || item == 0 {
                    break
                }
            }
        }
        i = i + 1
    }
    lexer.lex_free(lex)
    if bad == 0 {
        return true
    }
    let slot = mem.stack(8, 8)
    mem.store_usize(slot, 0)
    if keep_directive_location(slot, path, source, end - where) {
        directive_error(slot, mem.literal("\""))
        ffi.lml_free(mem.load_usize(slot))
    }
    args_log.err_value(bad)
    args_log.err_value(mem.literal("\": unused parameter.\n"))
    return false
}

fn handle_make_medium(ctx: usize, mname: usize, pl: usize) {
    let ctm: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let med: usize = mem.stack(layout.PBRT_MEDIUM_SIZE, 16)
    let arr_cnt: usize = mem.stack(4, 4)
    let pre_sa: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let pre_ss: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let sc: usize = mem.load_usize(ctx)
    let st: usize = cur_state(ctx)
    render_object_transform(ctx, st + layout.PBRT_GFX_STATE_TRANSFORM, ctm)
    mem.fill(med, 0, layout.PBRT_MEDIUM_SIZE as i64 as usize)
    let rgb_state: usize = cur_state(ctx)
    let rgb_cs: usize = mem.load_usize(rgb_state + layout.PBRT_GFX_STATE_RGB_SPACE)
    let rgb0_slot: usize = med + layout.PBRT_MEDIUM_RGB_SPACES
    let rgb0_cs: usize = literal_rgb_space(pl, mem.literal("sigma_a"), rgb_cs)
    mem.store_usize(rgb0_slot, rgb0_cs)
    let rgb1_slot: usize = med + layout.PBRT_MEDIUM_RGB_SPACES + 8
    let rgb1_cs: usize = literal_rgb_space(pl, mem.literal("sigma_s"), rgb_cs)
    mem.store_usize(rgb1_slot, rgb1_cs)
    let rgb2_cs: usize = literal_rgb_space(pl, mem.literal("Le"), rgb_cs)
    mem.store_usize(med + layout.PBRT_MEDIUM_RGB_SPACES + 16, rgb2_cs)
    let f0: usize = med + layout.PBRT_MEDIUM_KIND
    let f2: usize = med + layout.PBRT_MEDIUM_BOUNDS
    let f3: usize = med + layout.PBRT_MEDIUM_SIGMA_A_RGB
    let f4: usize = med + layout.PBRT_MEDIUM_SIGMA_S_RGB
    let f5: usize = med + layout.PBRT_MEDIUM_LE_RGB
    let f7: usize = med + layout.PBRT_MEDIUM_LE_SCALE
    let f9: usize = med + layout.PBRT_MEDIUM_TEMPERATURE_OFFSET
    let f10: usize = med + layout.PBRT_MEDIUM_TEMPERATURE_SCALE
    let f11: usize = med + layout.PBRT_MEDIUM_NX
    let f12: usize = med + layout.PBRT_MEDIUM_NY
    let f13: usize = med + layout.PBRT_MEDIUM_NZ
    let f14: usize = med + layout.PBRT_MEDIUM_DENSITY
    let f15: usize = med + layout.PBRT_MEDIUM_TEMPERATURE
    let f16: usize = med + layout.PBRT_MEDIUM_EMISSION_SCALE
    let f17: usize = med + layout.PBRT_MEDIUM_SIGMA_A_GRID
    let f18: usize = med + layout.PBRT_MEDIUM_SIGMA_S_GRID
    let f19: usize = med + layout.PBRT_MEDIUM_LE_GRID
    let f21: usize = med + layout.PBRT_MEDIUM_IS_EMISSIVE
    let f22: usize = med + layout.PBRT_MEDIUM_CLOUD_DENSITY
    let f23: usize = med + layout.PBRT_MEDIUM_CLOUD_WISPINESS
    let f24: usize = med + layout.PBRT_MEDIUM_CLOUD_FREQUENCY
    mem.copy(med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM, ctm, layout.TRANSFORM_SIZE as i64 as usize)
    let one: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let zero: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let sc_v: f32 = lexer.pl_get_float(pl, mem.literal("scale"), 1.0 as f32)
    let lsc_v: f32 = lexer.pl_get_float(pl, mem.literal("Lescale"), 1.0 as f32)
    let g_v: f32 = lexer.pl_get_float(pl, mem.literal("g"), 0.0 as f32)
    let p0_v: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("p0"), zero)
    let p1_v: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("p1"), one)
    let b0: rec.Bounds3f = rec.Bounds3f { lo: p0_v, hi: rec.zero_vec3f() }
    let bnd: rec.Bounds3f = vec.with_bounds3f_1(b0, p1_v)
    codec.write_bounds3f(f2, bnd)
    mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, sc_v)
    mem.store_f32(f7, lsc_v)
    mem.store_f32(med + layout.PBRT_MEDIUM_G, g_v)
    let mtype: usize = lexer.pl_get_str(pl, mem.literal("type"), mem.literal("homogeneous"))
    let is_ug: i32 = ffi.lml_str_eq(mtype, mem.literal("uniformgrid"))
    let is_rg: i32 = ffi.lml_str_eq(mtype, mem.literal("rgbgrid"))
    let is_cl: i32 = ffi.lml_str_eq(mtype, mem.literal("cloud"))
    let bug: bool = is_ug != 0
    let brg: bool = is_rg != 0
    let bcl: bool = is_cl != 0
    if bug {
        mem.store_i32(f0, 1)
        parse_medium_coefficients(sc, pl, med)
        let sa_u: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("sigma_a"), one)
        let ss_u: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("sigma_s"), one)
        codec.write_vec3f(f3, sa_u)
        codec.write_vec3f(f4, ss_u)
        let nx_u: i32 = lexer.pl_get_int(pl, mem.literal("nx"), 1)
        let ny_u: i32 = lexer.pl_get_int(pl, mem.literal("ny"), 1)
        let nz_u: i32 = lexer.pl_get_int(pl, mem.literal("nz"), 1)
        let ux_pos: bool = nx_u > 0
        let uy_pos: bool = ny_u > 0
        let uz_pos: bool = nz_u > 0
        if !((ux_pos && uy_pos) && uz_pos) {
            return
        }
        let um0: rec.I64FlagResult = vec.smul_with_overflow_i64(nx_u as i64, ny_u as i64)
        let um1: rec.I64FlagResult = vec.smul_with_overflow_i64(um0.value, nz_u as i64)
        let nvox_u64: i64 = um1.value
        let um2: rec.I64FlagResult = vec.smul_with_overflow_i64(nvox_u64, 4 as i64)
        let dbytes_u: i64 = um2.value
        let uov: bool = (um0.flag || um1.flag) || um2.flag
        if uov || (dbytes_u > 536870912) {
            return
        }
        mem.store_i32(f11, nx_u)
        mem.store_i32(f12, ny_u)
        mem.store_i32(f13, nz_u)
        let tcut_u = lexer.pl_get_float(pl, mem.literal("temperaturecutoff"), 0.0 as f32)
        let toff_u = lexer.pl_get_float(pl, mem.literal("temperatureoffset"), tcut_u)
        let tsc_u: f32 = lexer.pl_get_float(pl, mem.literal("temperaturescale"), 1.0 as f32)
        mem.store_f32(f9, toff_u)
        mem.store_f32(f10, tsc_u)
        let df_u: usize = lexer.pl_get_floats(pl, mem.literal("density"), arr_cnt)
        let dc_u: i32 = mem.load_i32(arr_cnt)
        let has_du: bool = df_u != 0
        if has_du && (dc_u as i64 >= nvox_u64) {
            let dst_du: usize = ffi.lml_alloc_zero_with_hugepage_hint(dbytes_u)
            if dst_du != 0 {
                mem.copy(dst_du, df_u, dbytes_u as usize)
                mem.store_usize(f14, dst_du)
            }
        }
        let tf_u: usize = lexer.pl_get_floats(pl, mem.literal("temperature"), arr_cnt)
        let tc_u: i32 = mem.load_i32(arr_cnt)
        let has_tu: bool = tf_u != 0
        if has_tu && (tc_u as i64 >= nvox_u64) {
            let dst_tu: usize = ffi.lml_alloc_zero_with_hugepage_hint(dbytes_u)
            if dst_tu != 0 {
                mem.copy(dst_tu, tf_u, dbytes_u as usize)
                mem.store_usize(f15, dst_tu)
                mem.store_i32(f21, 1)
            }
        }
        // Temperature emission has unit normalization when no Le is given.
        mem.store_f32(f7, 1.0 as f32)
        parse_medium_emission(sc, pl, rgb_cs, med, 1.0 as f32)
        let norm = mem.load_f32(f7)
        let scales = lexer.pl_get_floats(pl, mem.literal("Lescale"), arr_cnt)
        let count = mem.load_i32(arr_cnt)
        if scales != 0 && count > 1 && count as i64 == nvox_u64 {
            let dst = ffi.lml_alloc_zero_with_hugepage_hint(dbytes_u)
            if dst != 0 {
                var k: usize = 0
                while k < count as usize {
                    mem.store_f32(dst + k * 4, mem.load_f32(scales + k * 4) * norm)
                    k += 1
                }
                mem.store_usize(f16, dst)
            }
        } else if count == 1 {
            mem.store_f32(f7, lsc_v * norm)
        }
        media.medium_build_majorant(med)
    } else {
        if brg {
            mem.store_i32(f0, 2)
            let nx_r: i32 = lexer.pl_get_int(pl, mem.literal("nx"), 1)
            let ny_r: i32 = lexer.pl_get_int(pl, mem.literal("ny"), 1)
            let nz_r: i32 = lexer.pl_get_int(pl, mem.literal("nz"), 1)
            let rx_pos: bool = nx_r > 0
            let ry_pos: bool = ny_r > 0
            let rz_pos: bool = nz_r > 0
            if !((rx_pos && ry_pos) && rz_pos) {
                return
            }
            let rm0: rec.I64FlagResult = vec.smul_with_overflow_i64(nx_r as i64, ny_r as i64)
            let rm1: rec.I64FlagResult = vec.smul_with_overflow_i64(rm0.value, nz_r as i64)
            let rm2: rec.I64FlagResult = vec.smul_with_overflow_i64(rm1.value, 3)
            let nflt_r64: i64 = rm2.value
            let rm3: rec.I64FlagResult = vec.smul_with_overflow_i64(nflt_r64, 4 as i64)
            let rbytes: i64 = rm3.value
            let rov01: bool = rm0.flag || rm1.flag
            let rov: bool = rov01 || (rm2.flag || rm3.flag)
            if rov || (rbytes > 536870912) {
                return
            }
            mem.store_i32(f11, nx_r)
            mem.store_i32(f12, ny_r)
            mem.store_i32(f13, nz_r)
            let saf_r: usize = lexer.pl_get_floats(pl, mem.literal("sigma_a"), arr_cnt)
            let sac_r: i32 = mem.load_i32(arr_cnt)
            let has_sar: bool = saf_r != 0
            if has_sar && (sac_r as i64 >= nflt_r64) {
                let dst_sar: usize = ffi.lml_alloc_zero_with_hugepage_hint(rbytes)
                if dst_sar != 0 {
                    mem.copy(dst_sar, saf_r, rbytes as usize)
                    mem.store_usize(f17, dst_sar)
                }
            }
            let ssf_r: usize = lexer.pl_get_floats(pl, mem.literal("sigma_s"), arr_cnt)
            let ssc_r: i32 = mem.load_i32(arr_cnt)
            let has_ssr: bool = ssf_r != 0
            if has_ssr && (ssc_r as i64 >= nflt_r64) {
                let dst_ssr: usize = ffi.lml_alloc_zero_with_hugepage_hint(rbytes)
                if dst_ssr != 0 {
                    mem.copy(dst_ssr, ssf_r, rbytes as usize)
                    mem.store_usize(f18, dst_ssr)
                }
            }
            let lef_r: usize = lexer.pl_get_floats(pl, mem.literal("Le"), arr_cnt)
            let lec_r: i32 = mem.load_i32(arr_cnt)
            let has_ler: bool = lef_r != 0
            if has_ler && (lec_r as i64 >= nflt_r64) {
                let dst_ler: usize = ffi.lml_alloc_zero_with_hugepage_hint(rbytes)
                if dst_ler != 0 {
                    mem.copy(dst_ler, lef_r, rbytes as usize)
                    mem.store_usize(f19, dst_ler)
                    mem.store_i32(f21, 1)
                }
            }
            media.medium_build_majorant(med)
        } else {
            if bcl {
                mem.store_i32(f0, 3)
                // CloudMedium ignores scale and sorts the opposite corners.
                mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, 1.0)
                let pair = rec.Bounds3f { lo: p0_v, hi: p0_v }
                codec.write_bounds3f(f2, linalg_shims.bounds3_union_pt(pair, p1_v))
                parse_medium_coefficients(sc, pl, med)
                let sa_c: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("sigma_a"), one)
                let ss_c: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("sigma_s"), one)
                codec.write_vec3f(f3, sa_c)
                codec.write_vec3f(f4, ss_c)
                let cd_c: f32 = lexer.pl_get_float(pl, mem.literal("density"), 1.0 as f32)
                let cw_c: f32 = lexer.pl_get_float(pl, mem.literal("wispiness"), 1.0 as f32)
                let cf_c: f32 = lexer.pl_get_float(pl, mem.literal("frequency"), 5.0 as f32)
                mem.store_f32(f22, cd_c)
                mem.store_f32(f23, cw_c)
                mem.store_f32(f24, cf_c)
            } else {
                let is_nv: i32 = ffi.lml_str_eq(mtype, mem.literal("nanovdb"))
                if is_nv != 0 {
                    mem.store_i32(f0, 4)
                    parse_medium_coefficients(sc, pl, med)
                    let sa_nv: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("sigma_a"), one)
                    let ss_nv: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("sigma_s"), one)
                    let le_nv: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("Le"), zero)
                    codec.write_vec3f(f3, sa_nv)
                    codec.write_vec3f(f4, ss_nv)
                    codec.write_vec3f(f5, le_nv)
                    let tcut_nv: f32 = lexer.pl_get_float(pl, mem.literal("temperaturecutoff"), 0.0 as f32)
                    let toff_nv: f32 = lexer.pl_get_float(pl, mem.literal("temperatureoffset"), tcut_nv)
                    let tsc_nv: f32 = lexer.pl_get_float(pl, mem.literal("temperaturescale"), 1.0 as f32)
                    mem.store_f32(f9, toff_nv)
                    mem.store_f32(f10, tsc_nv)
                    let fn_nv: usize = lexer.pl_get_str(pl, mem.literal("filename"), 0)
                    if fn_nv != 0 {
                        let nv_cd: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
                        let nv_full: usize = resolve_input(nv_cd, fn_nv)
                        if nv_full != 0 {
                            let nv_gn: usize = lexer.pl_get_str(pl, mem.literal("gridname"), mem.literal("density"))
                            let nv_tn: usize = lexer.pl_get_str(pl, mem.literal("temperaturename"), mem.literal("temperature"))
                            let dg: usize = ffi.lml_alloc_zero(112)
                            if dg != 0 {
                                let dg_ok: i32 = nanovdb.nanovdb_read_file(nv_full, nv_gn, dg)
                                if dg_ok != 0 {
                                    mem.store_usize(f14, dg)
                                    let nv_bnd: rec.Bounds3f = nanovdb.nanovdb_world_bounds_f32(dg)
                                    codec.write_bounds3f(f2, nv_bnd)
                                    let tg: usize = ffi.lml_alloc_zero(112)
                                    if tg != 0 {
                                        let tg_ok: i32 = nanovdb.nanovdb_read_file(nv_full, nv_tn, tg)
                                        if tg_ok != 0 {
                                            mem.store_usize(f15, tg)
                                            let tg_bnd: rec.Bounds3f = nanovdb.nanovdb_world_bounds_f32(tg)
                                            let nv_ubnd: rec.Bounds3f = linalg_shims.bounds3_union_box(nv_bnd, tg_bnd)
                                            codec.write_bounds3f(f2, nv_ubnd)
                                            mem.store_i32(f21, 1)
                                        } else {
                                            ffi.lml_free(tg)
                                        }
                                    }
                                } else {
                                    ffi.lml_free(dg)
                                }
                            }
                            ffi.lml_free(nv_full)
                        }
                    }
                    let pLe_nv: usize = lexer.pl_find(pl, mem.literal("Le"))
                    if pLe_nv != 0 {
                        mem.store_i32(f21, 1)
                        if mem.load_usize(f15) == 0 {
                            mem.store_f32(f7, light_illuminant_scale(rgb2_cs, lsc_v))
                        }
                    }
                    media.medium_build_majorant(med)
                } else {
                    var visit_homo_no_pre: bool = false
                    mem.store_i32(f0, 0)
                    let pre_nm: usize = lexer.pl_get_str(pl, mem.literal("preset"), 0)
                    var sa_h: rec.Vec3f = rec.zero_vec3f()
                    var ss_h: rec.Vec3f = rec.zero_vec3f()
                    if pre_nm != 0 {
                        let pre_ok: i32 = bssrdf.measured_sss_preset(pre_nm, pre_sa, pre_ss)
                        if pre_ok != 0 {
                            let psa_v: rec.Vec3f = codec.read_vec3f(pre_sa)
                            let pss_v: rec.Vec3f = codec.read_vec3f(pre_ss)
                            mem.store_usize(rgb0_slot, 0)
                            mem.store_usize(rgb1_slot, 0)
                            sa_h = psa_v
                            ss_h = pss_v
                        } else {
                            visit_homo_no_pre = true
                        }
                    } else {
                        visit_homo_no_pre = true
                    }
                    if visit_homo_no_pre {
                        parse_medium_coefficients(sc, pl, med)
                        let sa_h0: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("sigma_a"), one)
                        let ss_h0: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("sigma_s"), one)
                        sa_h = sa_h0
                        ss_h = ss_h0
                    }
                    codec.write_vec3f(f3, sa_h)
                    codec.write_vec3f(f4, ss_h)
                    parse_medium_emission(sc, pl, rgb_cs, med, lsc_v)
                }
            }
        }
    }
    let mid_new: i32 = scene.scene_add_medium(sc, med)
    if !(mid_new >= 0) {
        return
    }
    name_table_put(ctx + layout.PBRT_PARSE_CTX_NAMED_MEDIA, ctx + layout.PBRT_PARSE_CTX_N_MEDIA, ctx + layout.PBRT_PARSE_CTX_CAP_MEDIA, mname, mid_new)
}

// Resolve fixed sources at declaration time. A portal with no image instead
// converts its spectrum to a single RGB texel, as in InfiniteLight::Create.
// Normalize by the color space's illuminant before applying power or illuminance.
fn light_illuminant_scale(cs: usize, scale: f32) -> f32 {
    let phot = spectrum.colorspace_illuminant_photometric(cs)
    return if phot > 0.0 as f32 { scale / phot } else { scale }
}

// Both infinite image lights use the stored texels. A portal without a
// filename gets a one-pixel sRGB image converted from its spectrum.
fn infinite_image_scale(img: usize, scale: f32, ev: f32) -> f32 {
    let cs = spectrum.colorspace_for_image(mem.load_i32(img + layout.PBRT_IMAGE_COLOR_SPACE))
    let norm = light_illuminant_scale(cs, scale)
    if !(ev > 0.0 as f32) {
        return norm
    }
    let width = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let height = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let lum = cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB + layout.SQUARE_MATRIX3_ELEMENTS + 12
    var sum: f64 = 0.0
    var y: i32 = 0
    while y < height {
        let v = (y as f32 + 0.5 as f32) / height as f32
        var x: i32 = 0
        while x < width {
            let u = (x as f32 + 0.5 as f32) / width as f32
            let dir = env_map.equal_area_square_to_sphere(rec.Vec2f { x: u, y: v })
            if dir.z > 0.0 as f32 {
                // v4 widens before the first product and accumulates each channel separately.
                var c: i32 = 0
                while c < 3 {
                    let value = image_io.image_get_channel(img, x, y, c, 1) as f64
                    let weight = mem.load_f32(lum + c as usize * 4) as f64
                    sum = sum + value * weight * dir.z as f64
                    c = c + 1
                }
            }
            x = x + 1
        }
        y = y + 1
    }
    let solid_angle = (12.566370614359172 as f32) as f64 / (width as f64 * height as f64)
    let ke = (sum * solid_angle) as f32
    return if ke > 0.0 as f32 { norm * (ev / ke) } else { norm }
}

// Sample the original input on the visible 1 nm grid. Only light and Le
// callers apply photometric normalization to the resulting table.
fn parse_dense_spectrum(sc: usize, p: usize) -> usize {
    if p == 0 {
        return 0
    }
    let kind = mem.load_i32(p)
    let n = mem.load_i32(p + layout.PBRT_PARAM_COUNT)
    let values = mem.load_usize(p + layout.PBRT_PARAM_FVALS)
    if kind == 9 {
        if n <= 0 || values == 0 {
            return 0
        }
        return scene.scene_blackbody(sc, mem.load_f32(values))
    }
    if kind != 8 {
        return 0
    }
    let name = mem.load_usize(p + layout.PBRT_PARAM_SVAL)
    if name != 0 {
        let nf = mem.stack(4, 4)
        let norm = mem.stack(4, 4)
        mem.store_i32(nf, 0)
        mem.store_i32(norm, 0)
        let pairs = spectrum_data.find_named_spectrum(name, nf, norm)
        let count = mem.load_i32(nf)
        if pairs == 0 || count < 2 || (count & 1) != 0 {
            return 0
        }
        return scene.scene_emission_pairs(sc, pairs, count, mem.load_i32(norm) + 1)
    }
    if values == 0 || n < 2 || (n & 1) != 0 {
        return 0
    }
    var prev = mem.load_f32(values)
    if prev != prev {
        return 0
    }
    var i: i32 = 2
    while i < n {
        let lambda = mem.load_f32(values + i as usize * 4)
        if !(lambda > prev) {
            return 0
        }
        prev = lambda
        i = i + 2
    }
    return scene.scene_emission_pairs(sc, values, n, 0)
}

fn medium_spectrum_values(sc: usize, pl: usize, name: usize) -> usize {
    let table = parse_dense_spectrum(sc, lexer.pl_find(pl, name))
    return if table != 0 { table + layout.PBRT_EMISSION_VALUES } else { 0 }
}

// RGB grid voxels and measured presets use their own data instead.
fn parse_medium_coefficients(sc: usize, pl: usize, med: usize) {
    let sa = medium_spectrum_values(sc, pl, mem.literal("sigma_a"))
    let ss = medium_spectrum_values(sc, pl, mem.literal("sigma_s"))
    mem.store_usize(med + layout.PBRT_MEDIUM_SIGMA_A_TABLE, sa)
    mem.store_usize(med + layout.PBRT_MEDIUM_SIGMA_S_TABLE, ss)
}

// A portal without a file stores SpectrumToXYZ(L) in a one-pixel sRGB
// image. Keep signed channels until the radiance lookup so the distribution
// uses the original RGB mean. RGB literals are illuminants in the source space.
fn portal_input_rgb(sc: usize, pl: usize, active: usize, fallback: rec.Vec3f) -> rec.Vec3f {
    let param = lexer.pl_find(pl, mem.literal("L"))
    let space = if active == 0 { data.cs_srgb() } else { active }
    var values: usize = 0
    if param == 0 {
        // Without L, integrate the active color space's illuminant before
        // converting to the portal image's sRGB color space.
        values = mem.load_usize(space + layout.RGB_COLOR_SPACE_ILLUMINANT)
        if values == 0 {
            return fallback
        }
    } else if mem.load_i32(param) == 4 {
        // Four-wide evaluation needs one extra lane beyond 830 nm.
        values = mem.stack(1888, 32)
        let rgb = lexer.pl_get_vec3(pl, mem.literal("L"), fallback)
        let poly = spectrum.rgb_unbounded_bake_in_space(space, rgb)
        var offset: usize = 0
        while offset < 471 {
            let nm = (offset + 360) as f32
            let lambda = rec.F32x4 { x: nm, y: nm + 1.0, z: nm + 2.0, w: nm + 3.0 }
            let intensities = spectrum.rgb_poly4_illum_eval_in_space(space, poly, lambda)
            codec.write_f32x4(values + offset * 4, intensities)
            offset = offset + 4
        }
    } else {
        let table = parse_dense_spectrum(sc, param)
        if table == 0 {
            return lexer.pl_get_vec3_unnorm(pl, mem.literal("L"), fallback)
        }
        values = table + layout.PBRT_EMISSION_VALUES
    }
    var sum = rec.zero_f32x4()
    var i: usize = 0
    while i < 471 {
        let v = mem.load_f32(values + i * 4)
        let weights = codec.read_f32x4(data.spec_cie_xyz() + i * 16)
        let val = rec.F32x4 { x: v, y: v, z: v, w: v }
        sum = vec.fadd_f32x4(sum, vec.fmul_f32x4(val, weights))
        i = i + 1
    }
    let y_integral: f32 = 106.856895
    let xyz = linalg_shims.vec3_make(sum.x / y_integral, sum.y / y_integral, sum.z / y_integral)
    return linalg_shims.mat3_mul_vec3(data.cs_srgb() + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ, xyz)
}

fn parse_emission(sc: usize, pl: usize, name: usize, cs: usize, scale: f32, rgbp: usize, scalep: usize, source: usize, tag: usize) -> bool {
    let p = lexer.pl_find(pl, name)
    if p != 0 {
        let kind = mem.load_i32(p)
        if kind == 8 || kind == 9 {
            let table = parse_dense_spectrum(sc, p)
            if table == 0 {
                return false
            }
            let y: f32 = mem.load_f32(table + layout.PBRT_EMISSION_LUMINANCE)
            let nonzero: bool = y > 0.0 as f32
            let effective: f32 = if nonzero { scale / y } else { 0.0 as f32 }
            mem.store_f32(scalep, effective)
            codec.write_vec3f(rgbp, rec.zero_vec3f())
            mem.store_usize(source, table)
            mem.store_i32(tag, 2)
            return true
        }
    }
    let one: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let v: rec.Vec3f = lexer.pl_get_vec3(pl, name, one)
    let space: usize = literal_rgb_space(pl, name, cs)
    mem.store_f32(scalep, light_illuminant_scale(space, scale))
    codec.write_vec3f(rgbp, v)
    mem.store_usize(source, space)
    mem.store_i32(tag, 0)
    return true
}

// Homogeneous and scalar grids borrow sampled spectra from the scene.
// The RGB grid owns its emission voxels in the same pointer slot.
fn parse_medium_emission(sc: usize, pl: usize, cs: usize, med: usize, scale: f32) {
    let name = mem.literal("Le")
    let param = lexer.pl_find(pl, name)
    if param == 0 {
        return
    }
    let rgbp = med + layout.PBRT_MEDIUM_LE_RGB
    let scalep = med + layout.PBRT_MEDIUM_LE_SCALE
    let emission = med + layout.PBRT_MEDIUM_IS_EMISSIVE
    var table: usize = 0
    if mem.load_i32(param) == 0 {
        // A scalar Le denotes a flat spectrum independent of the RGB illuminant.
        let value = lexer.pl_get_float(pl, name, 0.0 as f32)
        let pairs = mem.stack(4 * 4, 8)
        mem.store_f32(pairs, 360.0 as f32)
        mem.store_f32(pairs + 4, value)
        mem.store_f32(pairs + 2 * 4, 830.0 as f32)
        mem.store_f32(pairs + 3 * 4, value)
        table = scene.scene_emission_pairs(sc, pairs, 4, 0)
        if table == 0 {
            return
        }
        let y = mem.load_f32(table + layout.PBRT_EMISSION_LUMINANCE)
        if !(y > 0.0 as f32) {
            return
        }
        mem.store_f32(scalep, scale / y)
    } else {
        let source = mem.stack(8, 8)
        let tag = mem.stack(4, 4)
        if !parse_emission(sc, pl, name, cs, scale, rgbp, scalep, source, tag) {
            return
        }
        if mem.load_i32(tag) != 2 {
            let rgb = codec.read_vec3f(rgbp)
            if rgb.x > 0.0 as f32 || rgb.y > 0.0 as f32 || rgb.z > 0.0 as f32 {
                mem.store_i32(emission, 1)
            } else {
                // A black spectrum has no photometric normalization.
                mem.store_f32(scalep, scale)
            }
            return
        }
        table = mem.load_usize(source)
    }
    mem.store_usize(med + layout.PBRT_MEDIUM_LE_GRID, table + layout.PBRT_EMISSION_VALUES)
    if mem.load_f32(scalep) > 0.0 as f32 {
        mem.store_i32(emission, 1)
    }
}

// Both lights build their frame in local space. SpotLight::Create uses
// the inverse of its rounded frame. DistantLight::Create uses its columns.
fn oriented_light_transform(ctm: usize, origin: rec.Vec3f, target: rec.Vec3f, out: usize, distant: bool) {
    let orient = mem.stack(layout.TRANSFORM_SIZE, 32)
    let shift = mem.stack(layout.TRANSFORM_SIZE, 32)
    let local = mem.stack(layout.TRANSFORM_SIZE, 32)
    let d = if distant { linalg_shims.vec3_sub(origin, target) } else { linalg_shims.vec3_sub(target, origin) }
    let axis = linalg_shims.vec3_normalize(d)
    let fallback = if distant { linalg_shims.vec3_make(0.0, 0.0, -1.0) } else { linalg_shims.vec3_make(0.0, 0.0, 1.0) }
    let dir = if linalg_shims.vec3_len_sq(axis) > 0.0 { axis } else { fallback }
    let basis = linalg_shims.frame_from_unit_z(dir)
    linalg_shims.xform_identity(orient)
    let inv = orient + layout.TRANSFORM_INVERSE
    codec.write_vec3f(inv, basis.x)
    codec.write_vec3f(inv + 16, basis.y)
    codec.write_vec3f(inv + 32, basis.z)
    if distant {
        linalg_shims.mat4_transpose(inv, orient)
        linalg_shims.mat4_invert(orient, inv)
        animated.compose(ctm, orient, out)
        return
    }
    linalg_shims.mat4_invert(inv, orient)
    linalg_shims.xform_translate(origin, shift)
    animated.compose(shift, orient, local)
    animated.compose(ctm, local, out)
}

fn handle_light(ctx: usize, ltype: usize, pl: usize) -> bool {
    var visit_add_I: bool = false
    let ctm: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let lt: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    let arr_cnt: usize = mem.stack(4, 4)
    let sc: usize = mem.load_usize(ctx)
    let st: usize = cur_state(ctx)
    render_object_transform(ctx, st + layout.PBRT_GFX_STATE_TRANSFORM, ctm)
    let ctm_m: usize = ctm + layout.TRANSFORM_MATRIX
    let omed: i32 = mem.load_i32(st + layout.PBRT_GFX_STATE_OUTSIDE_MEDIUM)
    mem.fill(lt, 0, layout.PBRT_LIGHT_SIZE as i64 as usize)
    let rgb_state: usize = cur_state(ctx)
    let rgb_cs: usize = mem.load_usize(rgb_state + layout.PBRT_GFX_STATE_RGB_SPACE)
    let input_space: usize = lt + layout.PBRT_LIGHT_SPECTRUM_TABLE
    let f0: usize = lt + layout.PBRT_LIGHT_KIND
    let f2: usize = lt + layout.PBRT_LIGHT_RGB
    let f3: usize = lt + layout.PBRT_LIGHT_SCALE
    let f4: usize = lt + layout.PBRT_LIGHT_POSITION_OR_DIRECTION
    let f5: usize = lt + layout.PBRT_LIGHT_DIRECTION
    let f6: usize = lt + layout.PBRT_LIGHT_P0
    let f7: usize = lt + layout.PBRT_LIGHT_P1
    let f11: usize = lt + layout.PBRT_LIGHT_AUX
    mem.copy(lt + layout.PBRT_LIGHT_RENDER_FROM_LIGHT, ctm, layout.TRANSFORM_SIZE as i64 as usize)
    mem.store_i32(lt + layout.PBRT_LIGHT_MESH_ID, -1)
    mem.store_i32(lt + layout.PBRT_LIGHT_MEDIUM_ID, omed)
    let one: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let zero: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let z1: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let sc_in: f32 = lexer.pl_get_float(pl, mem.literal("scale"), 1.0 as f32)
    let is_pt: i32 = ffi.lml_str_eq(ltype, mem.literal("point"))
    var sc_I: f32 = 0.0
    var key: usize = 0
    var sc_fix: f32 = 0.0
    if is_pt != 0 {
        mem.store_i32(f0, 0)
        let fr_pt: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("from"), zero)
        let pos_pt: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, fr_pt)
        codec.write_vec3f(f4, pos_pt)
        let pt_pwr: f32 = lexer.pl_get_float(pl, mem.literal("power"), -1.0 as f32)
        let pt_hp: bool = pt_pwr > 0.0 as f32
        let pt_sc_f: f32 = if pt_hp { pt_pwr / 12.566370614359172 as f32 } else { 1.0 as f32 }
        sc_I = pt_sc_f
        visit_add_I = true
    } else {
        let is_sp: i32 = ffi.lml_str_eq(ltype, mem.literal("spot"))
        if is_sp != 0 {
            mem.store_i32(f0, 1)
            let fr_sp: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("from"), zero)
            let to_sp: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("to"), z1)
            let spot = lt + layout.PBRT_LIGHT_RENDER_FROM_LIGHT
            oriented_light_transform(ctm, fr_sp, to_sp, spot, false)
            let pw_fr = linalg_shims.mat4_apply_point(spot, zero)
            let dir_sp = linalg_shims.vec3_normalize(linalg_shims.mat4_apply_vec(spot, z1))
            let ca_deg: f32 = lexer.pl_get_float(pl, mem.literal("coneangle"), 30.0 as f32)
            let cd_deg: f32 = lexer.pl_get_float(pl, mem.literal("conedeltaangle"), 5.0 as f32)
            let cf_deg = ffi.maxnum_f32(0.0 as f32, ca_deg - cd_deg)
            let ca_rad: f32 = ca_deg * 0.017453292 as f32
            let cf_rad: f32 = cf_deg * 0.017453292 as f32
            let cos_tot: f32 = ffi.lml_cosf(ca_rad)
            let cos_fal: f32 = ffi.lml_cosf(cf_rad)
            codec.write_vec3f(f4, pw_fr)
            codec.write_vec3f(f5, dir_sp)
            mem.store_f32(f6, cos_tot)
            mem.store_f32(f7, cos_fal)
            let sp_pwr: f32 = lexer.pl_get_float(pl, mem.literal("power"), -1.0 as f32)
            let sp_hp: bool = sp_pwr > 0.0 as f32
            let sp_t0: f32 = 1.0 as f32 - cos_fal
            let sp_ke: f32 = 6.2831855 as f32 * (sp_t0 + (0.5 as f32 * (cos_fal - cos_tot)))
            let sp_do: bool = sp_hp && (sp_ke > 0.0 as f32)
            let sp_sc_f: f32 = if sp_do { sp_pwr / sp_ke } else { 1.0 as f32 }
            sc_I = sp_sc_f
            visit_add_I = true
        } else {
            var visit_add_L: bool = false
            let is_di: i32 = ffi.lml_str_eq(ltype, mem.literal("distant"))
            var sc_L: f32 = 0.0
            if is_di != 0 {
                mem.store_i32(f0, 2)
                let fr_di: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("from"), zero)
                let to_di: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("to"), z1)
                let distant = lt + layout.PBRT_LIGHT_RENDER_FROM_LIGHT
                oriented_light_transform(ctm, fr_di, to_di, distant, true)
                let wi_d0 = linalg_shims.mat4_apply_vec(distant, z1)
                let wi_d: rec.Vec3f = linalg_shims.vec3_normalize(wi_d0)
                codec.write_vec3f(f4, wi_d)
                let di_ev: f32 = lexer.pl_get_float(pl, mem.literal("illuminance"), -1.0 as f32)
                let di_he: bool = di_ev > 0.0 as f32
                let di_sc_f: f32 = if di_he { di_ev } else { 1.0 as f32 }
                sc_L = di_sc_f
                visit_add_L = true
            } else {
                let is_pr: i32 = ffi.lml_str_eq(ltype, mem.literal("projection"))
                if is_pr != 0 {
                    let fn_pr0: usize = lexer.pl_get_str(pl, mem.literal("filename"), 0)
                    var fn_pr: usize = 0
                    if fn_pr0 == 0 {
                        let fn_pr1: usize = lexer.pl_get_str(pl, mem.literal("mapname"), 0)
                        fn_pr = fn_pr1
                    } else {
                        fn_pr = fn_pr0
                    }
                    if fn_pr == 0 {
                        return true
                    }
                    let pr_cd: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
                    let pr_full: usize = resolve_input(pr_cd, fn_pr)
                    if pr_full == 0 {
                        return true
                    }
                    let img_pr: usize = ffi.lml_alloc_zero(40)
                    if img_pr == 0 {
                        ffi.lml_free(pr_full)
                        return true
                    }
                    let prok: i32 = image_io.image_read(pr_full, img_pr)
                    ffi.lml_free(pr_full)
                    if prok == 0 {
                        ffi.lml_free(img_pr)
                        return true
                    }
                    scene.scene_add_image(sc, img_pr)
                    let fov_pr: f32 = lexer.pl_get_float(pl, mem.literal("fov"), 90.0 as f32)
                    let thf_pr: f32 = ffi.lml_tanf(fov_pr * 0.008726646 as f32)
                    let pr_csid: i32 = mem.load_i32(img_pr + layout.PBRT_IMAGE_COLOR_SPACE)
                    let pr_cs: usize = spectrum.colorspace_for_image(pr_csid)
                    let scale_eff = light_illuminant_scale(pr_cs, sc_in)
                    let pr_w: i32 = mem.load_i32(img_pr + layout.PBRT_IMAGE_WIDTH)
                    let pr_h: i32 = mem.load_i32(img_pr + layout.PBRT_IMAGE_HEIGHT)
                    let pr_wf: f32 = pr_w as f32
                    let pr_hf: f32 = pr_h as f32
                    let pr_hpos: bool = pr_h > 0
                    let pr_asp: f32 = if pr_hpos { pr_wf / pr_hf } else { 1.0 as f32 }
                    let pr_pwr: f32 = lexer.pl_get_float(pl, mem.literal("power"), -1.0 as f32)
                    let pr_wh_ok: bool = pr_hpos && (pr_pwr > 0.0 as f32)
                    var pr_sc_fin: f32 = 0.0
                    if pr_wh_ok && (pr_w > 0) {
                        let pr_ly0p: usize = pr_cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB + layout.SQUARE_MATRIX3_ELEMENTS + 12
                        let pr_ly1p: usize = pr_cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB + layout.SQUARE_MATRIX3_ELEMENTS + 16
                        let pr_ly2p: usize = pr_cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB + layout.SQUARE_MATRIX3_ELEMENTS + 20
                        let pr_ly0: f32 = mem.load_f32(pr_ly0p)
                        let pr_ly1: f32 = mem.load_f32(pr_ly1p)
                        let pr_ly2: f32 = mem.load_f32(pr_ly2p)
                        let pr_gt1: bool = pr_asp > 1.0 as f32
                        let pr_inva: f32 = 1.0 as f32 / pr_asp
                        let pr_am: f32 = if pr_gt1 { pr_asp } else { pr_inva }
                        let pr_A: f32 = (4.0 as f32 * (thf_pr * thf_pr)) * pr_am
                        var pry: i32 = 0
                        var pr_sy: f32 = 0.0 as f32
                        while !(pry >= pr_h) {
                            var prx: i32 = 0
                            var pr_sx: f32 = pr_sy
                            while !(prx >= pr_w) {
                                let pr_dw = lights.projection_jacobian(prx, pry, pr_w, pr_h, thf_pr, pr_asp)
                                let pr_c0: f32 = image_io.image_get_channel(img_pr, prx, pry, 0, 1)
                                let pr_c1: f32 = image_io.image_get_channel(img_pr, prx, pry, 1, 1)
                                let pr_c2: f32 = image_io.image_get_channel(img_pr, prx, pry, 2, 1)
                                let red = pr_sx + (pr_c0 * pr_ly0) * pr_dw
                                let green = red + (pr_c1 * pr_ly1) * pr_dw
                                let pr_sx1 = green + (pr_c2 * pr_ly2) * pr_dw
                                let prx1: i32 = prx + 1
                                prx = prx1
                                pr_sx = pr_sx1
                            }
                            let pry1: i32 = pry + 1
                            pry = pry1
                            pr_sy = pr_sx
                        }
                        let pr_ke: f32 = (pr_A * pr_sy) / (pr_w as i64 * pr_h as i64) as f32
                        let pr_ke_ok: bool = pr_ke > 0.0 as f32
                        let pr_sc_d: f32 = if pr_ke_ok { scale_eff * (pr_pwr / pr_ke) } else { scale_eff }
                        pr_sc_fin = pr_sc_d
                    } else {
                        pr_sc_fin = scale_eff
                    }
                    let flip = mem.stack(layout.TRANSFORM_SIZE, 16)
                    linalg_shims.xform_scale(1.0, -1.0, 1.0, flip)
                    linalg_shims.xform_mul(ctm, flip, lt + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
                    let pos_pr: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, zero)
                    mem.store_i32(f0, 6)
                    codec.write_vec3f(f2, one)
                    mem.store_f32(f3, pr_sc_fin)
                    codec.write_vec3f(f4, pos_pr)
                    mem.store_f32(f6, thf_pr)
                    mem.store_f32(f7, pr_asp)
                    mem.store_usize(f11, img_pr)
                    scene.scene_add_light(sc, lt)
                    return true
                }
                let is_gn: i32 = ffi.lml_str_eq(ltype, mem.literal("goniometric"))
                if is_gn != 0 {
                    mem.store_i32(f0, 7)
                    // Compose swapYZ with the frame so that both ray directions
                    // and inverse density queries use the same map convention.
                    let swap = mem.stack(layout.TRANSFORM_SIZE, 16)
                    linalg_shims.xform_identity(swap)
                    var part: usize = 0
                    while part < 2 {
                        let mat = swap + part * layout.SQUARE_MATRIX4_SIZE
                        mem.store_f32(mat + 5 * 4, 0.0)
                        mem.store_f32(mat + 6 * 4, 1.0)
                        mem.store_f32(mat + 9 * 4, 1.0)
                        mem.store_f32(mat + 10 * 4, 0.0)
                        part = part + 1
                    }
                    linalg_shims.xform_mul(ctm, swap, lt + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
                    let pos_gn: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, zero)
                    codec.write_vec3f(f4, pos_gn)
                    let fn_gn0: usize = lexer.pl_get_str(pl, mem.literal("filename"), 0)
                    var fn_gn: usize = 0
                    if fn_gn0 == 0 {
                        let fn_gn1: usize = lexer.pl_get_str(pl, mem.literal("mapname"), 0)
                        fn_gn = fn_gn1
                    } else {
                        fn_gn = fn_gn0
                    }
                    if fn_gn != 0 {
                        let gn_cd: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
                        let gn_full: usize = resolve_input(gn_cd, fn_gn)
                        if gn_full != 0 {
                            let img_gn: usize = ffi.lml_alloc_zero(40)
                            if img_gn == 0 {
                                ffi.lml_free(gn_full)
                            } else {
                                let gnok: i32 = image_io.image_read(gn_full, img_gn)
                                ffi.lml_free(gn_full)
                                if gnok != 0 {
                                    pyramid.goniometric_map(img_gn)
                                    scene.scene_add_image(sc, img_gn)
                                    mem.store_usize(f11, img_gn)
                                } else {
                                    ffi.lml_free(img_gn)
                                }
                            }
                        }
                    }
                    let gn_pwr: f32 = lexer.pl_get_float(pl, mem.literal("power"), -1.0 as f32)
                    if gn_pwr > 0.0 as f32 {
                        let gn_im: usize = mem.load_usize(f11)
                        var gn_sc_f: f32 = 0.0
                        if gn_im != 0 {
                            let gn_w: i32 = mem.load_i32(gn_im + layout.PBRT_IMAGE_WIDTH)
                            let gn_h: i32 = mem.load_i32(gn_im + layout.PBRT_IMAGE_HEIGHT)
                            let gn_wf: f32 = gn_w as f32
                            let gn_hf: f32 = gn_h as f32
                            var gny: i32 = 0
                            var gn_sy: f32 = 0.0 as f32
                            while !(gny >= gn_h) {
                                var gnx: i32 = 0
                                var gn_sx: f32 = gn_sy
                                while !(gnx >= gn_w) {
                                    let gn_yv = image_io.image_get_channel(gn_im, gnx, gny, 0, 1)
                                    let gn_sx1: f32 = gn_sx + gn_yv
                                    let gnx1: i32 = gnx + 1
                                    gnx = gnx1
                                    gn_sx = gn_sx1
                                }
                                let gny1: i32 = gny + 1
                                gny = gny1
                                gn_sy = gn_sx
                            }
                            let gn_ke: f32 = 12.566370614359172 as f32 * gn_sy / (gn_wf * gn_hf)
                            let gn_ke_ok: bool = gn_ke > 0.0 as f32
                            let gn_sc_id: f32 = if gn_ke_ok { gn_pwr / gn_ke } else { 1.0 as f32 }
                            gn_sc_f = gn_sc_id
                        } else {
                            let gn_sc_c: f32 = gn_pwr / 12.566370614359172 as f32
                            gn_sc_f = gn_sc_c
                        }
                        sc_I = gn_sc_f
                        visit_add_I = true
                    } else {
                        sc_I = 1.0 as f32
                        visit_add_I = true
                    }
                } else {
                    let is_in: i32 = ffi.lml_str_eq(ltype, mem.literal("infinite"))
                    if is_in == 0 {
                        return true
                    }
                    var visit_set_ptl: bool = false
                    var visit_inf_std: bool = false
                    let fn_inf: usize = lexer.pl_get_str(pl, mem.literal("filename"), 0)
                    var ptl_f: usize = 0
                    if fn_inf != 0 {
                        let cdir: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
                        let full: usize = resolve_input(cdir, fn_inf)
                        if full == 0 {
                            return true
                        }
                        let img_p: usize = ffi.lml_alloc_zero(40)
                        if img_p == 0 {
                            ffi.lml_free(full)
                            return true
                        }
                        let iok: i32 = image_io.image_read(full, img_p)
                        ffi.lml_free(full)
                        if iok == 0 {
                            ffi.lml_free(img_p)
                            return true
                        }
                        scene.scene_add_image(sc, img_p)
                        codec.write_vec3f(f2, one)
                        mem.store_usize(f11, img_p)
                        let inf_ev: f32 = lexer.pl_get_float(pl, mem.literal("illuminance"), -1.0 as f32)
                        mem.store_f32(f3, infinite_image_scale(img_p, sc_in, inf_ev))
                        let ptl_f_im: usize = lexer.pl_get_floats(pl, mem.literal("portal"), arr_cnt)
                        let ptl_c: i32 = mem.load_i32(arr_cnt)
                        let has_ptl: bool = ptl_f_im != 0
                        if has_ptl && (ptl_c >= 12) {
                            ptl_f = ptl_f_im
                            visit_set_ptl = true
                        } else {
                            visit_inf_std = true
                        }
                    } else {
                        var visit_unif_std: bool = false
                        let ui_ev: f32 = lexer.pl_get_float(pl, mem.literal("illuminance"), -1.0 as f32)
                        let ptl_f_ui: usize = lexer.pl_get_floats(pl, mem.literal("portal"), arr_cnt)
                        let ptl_c_ui: i32 = mem.load_i32(arr_cnt)
                        let has_ptl_ui: bool = ptl_f_ui != 0
                        if has_ptl_ui && (ptl_c_ui >= 12) {
                            let img_up: usize = ffi.lml_alloc_zero(40)
                            if img_up == 0 {
                                visit_unif_std = true
                            } else {
                                let up_ok: i32 = image.image_init(img_up, 1, 1, 3, 2, 0)
                                if up_ok != 0 {
                                    let L_ptl = portal_input_rgb(sc, pl, rgb_cs, one)
                                    mem.store_usize(input_space, 0)
                                    image.image_set_channel(img_up, 0, 0, 0, L_ptl.x)
                                    image.image_set_channel(img_up, 0, 0, 1, L_ptl.y)
                                    image.image_set_channel(img_up, 0, 0, 2, L_ptl.z)
                                    scene.scene_add_image(sc, img_up)
                                    codec.write_vec3f(f2, L_ptl)
                                    mem.store_f32(f3, infinite_image_scale(img_up, sc_in, ui_ev))
                                    mem.store_usize(f11, img_up)
                                    ptl_f = ptl_f_ui
                                    visit_set_ptl = true
                                } else {
                                    ffi.lml_free(img_up)
                                    visit_unif_std = true
                                }
                            }
                        } else {
                            visit_unif_std = true
                        }
                        if visit_unif_std {
                            mem.store_i32(f0, 4)
                            let ui_he: bool = ui_ev > 0.0 as f32
                            let ui_sc_f: f32 = if ui_he { ui_ev / 3.141592653589793 as f32 } else { 1.0 as f32 }
                            sc_L = ui_sc_f
                            visit_add_L = true
                        }
                    }
                    if visit_set_ptl {
                        let ptl_rfw_m: usize = (ctx + layout.PBRT_PARSE_CTX_WORLD_FROM_RENDER) + layout.TRANSFORM_INVERSE
                        let ptl_buf: usize = ffi.lml_alloc_zero(48 as i64)
                        if ptl_buf != 0 {
                            var pk: i32 = 0
                            loop {
                                let pk64: i64 = pk as i64
                                let pv_w: rec.Vec3f = codec.read_vec3f(ptl_f + (pk64 * 3) as usize * 4)
                                let pv_r: rec.Vec3f = linalg_shims.mat4_apply_point(ptl_rfw_m, pv_w)
                                codec.write_vec3f(ptl_buf + pk64 as usize * layout.VEC3F_SIZE, pv_r)
                                let pk1: i32 = pk + 1
                                if !(pk1 < 4) {
                                    break
                                }
                                pk = pk1
                            }
                            mem.store_usize(lt + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION, ptl_buf)
                            mem.store_i32(f0, 8)
                            scene.scene_add_light(sc, lt)
                            return true
                        }
                        visit_inf_std = true
                    }
                    if visit_inf_std {
                        mem.store_i32(f0, 5)
                        scene.scene_add_light(sc, lt)
                        return true
                    }
                }
            }
            if visit_add_L {
                key = mem.literal("L")
                sc_fix = sc_L
            }
        }
    }
    if visit_add_I {
        key = mem.literal("I")
        sc_fix = sc_I
    }
    let ready: bool = parse_emission(sc, pl, key, rgb_cs, sc_in, f2, f3, input_space, lt + layout.PBRT_LIGHT_SPECTRUM_KIND)
    if !ready {
        return false
    }
    mem.store_f32(f3, mem.load_f32(f3) * sc_fix)
    let lid: i32 = scene.scene_add_light(sc, lt)
    return lid >= 0
}

fn parse_tex_or_rgb(ctx: usize, pl: usize, name: usize, def: rec.Vec3f, out_tid: usize, out_rgb: usize) {
    let ta: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_TEXTURES)
    let tc: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_TEXTURES)
    let tn: usize = lexer.pl_get_tex_name(pl, name)
    let named_tid = name_table_find(ta, tc, tn)
    let tid = spectrum_texture(mem.load_usize(ctx), pl, name, named_tid)
    let rgb: rec.Vec3f = lexer.pl_get_vec3(pl, name, def)
    mem.store_i32(out_tid, tid)
    codec.write_vec3f(out_rgb, rgb)
}

fn parse_tex_or_rgb2(ctx: usize, pl: usize, n1: usize, n2: usize, def: rec.Vec3f, out_tid: usize, out_rgb: usize) {
    let p1: usize = lexer.pl_find(pl, n1)
    let nm: usize = if p1 != 0 { n1 } else { n2 }
    parse_tex_or_rgb(ctx, pl, nm, def, out_tid, out_rgb)
}

// Each image declaration owns its mapping. Only the decoded MIPMap is shared.
// UV mappings use the scale and offset in the texture itself, with no allocation.
fn mapping_kind(pl: usize) -> i32 {
    let name: usize = lexer.pl_get_str(pl, mem.literal("mapping"), 0)
    if name == 0 {
        return 0
    }
    let sph: i32 = ffi.lml_str_eq(name, mem.literal("spherical"))
    let cyl: i32 = ffi.lml_str_eq(name, mem.literal("cylindrical"))
    let pln: i32 = ffi.lml_str_eq(name, mem.literal("planar"))
    let c: bool = cyl != 0
    let p: bool = pln != 0
    let kind: i32 = if p { 3 } else { if c { 2 } else { sph } }
    return kind
}

// Both image and procedural mappings use a textureFromRender matrix followed
// by the two planar vectors and the coordinate system selector.
fn init_mapping(pl: usize, m: usize, kind: i32) {
    mem.store_i32(m + layout.IMAGE_MAPPING_KIND, kind)
    if kind != 3 {
        return
    }
    let vs: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("v1"), rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 })
    let vt: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("v2"), rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 })
    codec.write_vec3f(m + layout.IMAGE_MAPPING_OFFSET_U, vs)
    codec.write_vec3f(m + layout.IMAGE_MAPPING_OFFSET_V, vt)
}

fn parse_image_mapping(ctx: usize, pl: usize, state: usize, render_from_texture: usize) -> usize {
    let kind: i32 = mapping_kind(pl)
    if kind == 0 {
        return 0
    }
    let m: usize = ffi.lml_alloc_zero(layout.IMAGE_MAPPING_SIZE as i64)
    if m == 0 {
        return 0
    }
    render_object_transform(ctx, state + layout.PBRT_GFX_STATE_TRANSFORM, render_from_texture)
    mem.copy(m, render_from_texture + layout.TRANSFORM_INVERSE, layout.SQUARE_MATRIX4_SIZE as i64 as usize)
    init_mapping(pl, m, kind)
    return m
}

fn handle_texture(ctx: usize, tname: usize, ttype: usize, tclass: usize, pl: usize) {
    var visit_do_const: bool = false
    let render_from_texture: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let tex: usize = mem.stack(layout.PBRT_TEXTURE_SIZE, 8)
    let sc: usize = mem.load_usize(ctx)
    mem.fill(tex, 0, layout.PBRT_TEXTURE_SIZE as i64 as usize)
    let rgb_state: usize = cur_state(ctx)
    let rgb_cs: usize = mem.load_usize(rgb_state + layout.PBRT_GFX_STATE_RGB_SPACE)
    let input_space: usize = tex + layout.PBRT_TEXTURE_RGB_SPACE
    mem.store_usize(input_space, rgb_cs)
    let f0: usize = tex + layout.PBRT_TEXTURE_KIND
    let f1: usize = tex + layout.PBRT_TEXTURE_FLAGS
    let f2: usize = tex + layout.PBRT_TEXTURE_VALUE
    let f3: usize = tex + layout.PBRT_TEXTURE_U_SCALE
    let f4: usize = tex + layout.PBRT_TEXTURE_V_SCALE
    let f5: usize = tex + layout.PBRT_TEXTURE_U_OFFSET
    let f6: usize = tex + layout.PBRT_TEXTURE_V_OFFSET
    let f7: usize = tex + layout.PBRT_TEXTURE_MIP_MAP
    let f8: usize = tex + layout.PBRT_TEXTURE_EXTRA
    let us: f32 = lexer.pl_get_float(pl, mem.literal("uscale"), 1.0 as f32)
    let vs: f32 = lexer.pl_get_float(pl, mem.literal("vscale"), 1.0 as f32)
    let ud: f32 = lexer.pl_get_float(pl, mem.literal("udelta"), 0.0 as f32)
    let vd: f32 = lexer.pl_get_float(pl, mem.literal("vdelta"), 0.0 as f32)
    mem.store_f32(f3, us)
    mem.store_f32(f4, vs)
    mem.store_f32(f5, ud)
    mem.store_f32(f6, vd)
    let one_t: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let zero_t: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let is_im: i32 = ffi.lml_str_eq(tclass, mem.literal("imagemap"))
    if is_im != 0 {
        let fn_value: usize = lexer.pl_get_str(pl, mem.literal("filename"), 0)
        if fn_value == 0 {
            visit_do_const = true
        } else {
            let cdir: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
            let full: usize = resolve_input(cdir, fn_value)
            if full == 0 {
                visit_do_const = true
            } else {
                let ws: usize = lexer.pl_get_str(pl, mem.literal("wrap"), 0)
                var wrap: i32 = 0
                if ws != 0 {
                    let w_blk: i32 = ffi.lml_str_eq(ws, mem.literal("black"))
                    if w_blk != 0 {
                        wrap = 0
                    } else {
                        let w_cl: i32 = ffi.lml_str_eq(ws, mem.literal("clamp"))
                        let wm_c: i32 = if w_cl != 0 { 1 } else { 2 }
                        wrap = wm_c
                    }
                } else {
                    wrap = 2
                }
                let fs: usize = lexer.pl_get_str(pl, mem.literal("filter"), 0)
                var fmode: i32 = 0
                if fs != 0 {
                    let f_ewa: i32 = ffi.lml_str_eq(fs, mem.literal("ewa"))
                    if f_ewa != 0 {
                        fmode = 3
                    } else {
                        let f_tri: i32 = ffi.lml_str_eq(fs, mem.literal("trilinear"))
                        if f_tri != 0 {
                            fmode = 2
                        } else {
                            let f_pt: i32 = ffi.lml_str_eq(fs, mem.literal("point"))
                            let fm_p: i32 = if f_pt != 0 { 0 } else { 1 }
                            fmode = fm_p
                        }
                    }
                } else {
                    fmode = 1
                }
                let max_an: f32 = lexer.pl_get_float(pl, mem.literal("maxanisotropy"), 8.0 as f32)
                let im_fb: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("value"), one_t)
                codec.write_vec3f(f2, im_fb)
                let enc_s: usize = lexer.pl_get_str(pl, mem.literal("encoding"), 0)
                let mip_gamma: f32 = texture_io.gamma_value(enc_s)
                var mip_flags: i32 = 0
                if enc_s != 0 {
                    mip_flags = (ffi.lml_str_eq_ascii_icase(enc_s, mem.literal("linear")) != 0) as i32
                }
                var visit_im_chk_scale: bool = false
                let cached_mm: usize = mip_cache_find(ctx, full, wrap, fmode, max_an, mip_flags, mip_gamma)
                if cached_mm != 0 {
                    ffi.lml_free(full)
                    mem.store_usize(input_space, 0)
                    mem.store_i32(f0, 1)
                    mem.store_i32(f1, 1)
                    mem.store_usize(f7, cached_mm)
                    visit_im_chk_scale = true
                } else {
                    let mm: usize = ffi.lml_alloc_zero(layout.PBRT_MIP_MAP_SIZE as i64)
                    if mm == 0 {
                        ffi.lml_free(full)
                        visit_do_const = true
                    } else {
                        let put_ok: i32 = mip_cache_put(ctx, full, wrap, fmode, max_an, mm, mip_flags, mip_gamma)
                        ffi.lml_free(full)
                        if put_ok != 0 {
                            mem.store_usize(input_space, 0)
                            mem.store_i32(f0, 1)
                            mem.store_i32(f1, 0)
                            mem.store_usize(f7, mm)
                            visit_im_chk_scale = true
                        } else {
                            ffi.lml_free(mm)
                            visit_do_const = true
                        }
                    }
                }
                if visit_im_chk_scale {
                    let image_map: usize = parse_image_mapping(ctx, pl, rgb_state, render_from_texture)
                    mem.store_usize(f8, image_map)
                    let im_sc: f32 = lexer.pl_get_float(pl, mem.literal("scale"), 1.0 as f32)
                    // Per-declaration options must leave a shared mipmap unchanged.
                    let invert = lexer.pl_get_int(pl, mem.literal("invert"), 0)
                    if im_sc != 1.0 || invert != 0 {
                        let inner_tid: i32 = scene.scene_add_texture(sc, tex)
                        if inner_tid >= 0 {
                            let sc_pd: usize = ffi.lml_alloc_zero_with_hugepage_hint(layout.PBRT_PROC_TEX_DATA_SIZE as i64)
                            if sc_pd == 0 {
                                name_table_put(ctx + layout.PBRT_PARSE_CTX_NAMED_TEXTURES, ctx + layout.PBRT_PARSE_CTX_N_TEXTURES, ctx + layout.PBRT_PARSE_CTX_CAP_TEXTURES, tname, inner_tid)
                                return
                            }
                            mem.store_i32(sc_pd + layout.PBRT_PROC_TEX_DATA_TEX_A, inner_tid)
                            mem.store_i32(sc_pd + layout.PBRT_PROC_TEX_DATA_TEX_B, -1)
                            mem.store_i32(sc_pd + layout.PBRT_PROC_TEX_DATA_TEX_C, -1)
                            // Bit 1 marks an image operation, bit 0 requests inversion.
                            let options: i32 = if invert != 0 { 3 } else { 2 }
                            mem.store_i32(sc_pd + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM, options)
                            codec.write_vec3f(sc_pd + layout.PBRT_PROC_TEX_DATA_C0, one_t)
                            let sc_v3: rec.Vec3f = linalg_shims.vec3_make(im_sc, im_sc, im_sc)
                            codec.write_vec3f(sc_pd + layout.PBRT_PROC_TEX_DATA_C1, sc_v3)
                            mem.store_i32(f0, 4)
                            mem.store_i32(f1, 0)
                            codec.write_vec3f(f2, sc_v3)
                            mem.store_f32(f3, 1.0 as f32)
                            mem.store_f32(f4, 1.0 as f32)
                            mem.store_f32(f5, 0.0 as f32)
                            mem.store_f32(f6, 0.0 as f32)
                            mem.store_usize(f7, 0)
                            mem.store_usize(f8, sc_pd)
                        }
                    }
                }
            }
        }
    } else {
        let is_ptx: i32 = ffi.lml_str_eq(tclass, mem.literal("ptex"))
        if is_ptx != 0 {
            let fn_ptx: usize = lexer.pl_get_str(pl, mem.literal("filename"), 0)
            if fn_ptx == 0 {
                visit_do_const = true
            } else {
                let ptx_cd: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
                let ptx_full: usize = resolve_input(ptx_cd, fn_ptx)
                if ptx_full == 0 {
                    visit_do_const = true
                } else {
                    let ptx_obj: usize = ffi.lml_alloc_zero(112)
                    if ptx_obj == 0 {
                        ffi.lml_free(ptx_full)
                        visit_do_const = true
                    } else {
                        let ptx_ok: i32 = ptex.ptex_open(ptx_full, ptx_obj)
                        ffi.lml_free(ptx_full)
                        if ptx_ok != 0 {
                            mem.store_usize(input_space, 0)
                            mem.store_i32(f0, 12)
                            mem.store_usize(f8, ptx_obj)
                        } else {
                            ffi.lml_free(ptx_obj)
                            visit_do_const = true
                        }
                    }
                }
            }
        } else {
            let e_bil: i32 = ffi.lml_str_eq(tclass, mem.literal("bilerp"))
            let e_chk: i32 = ffi.lml_str_eq(tclass, mem.literal("checkerboard"))
            let e_scl: i32 = ffi.lml_str_eq(tclass, mem.literal("scale"))
            let e_mix: i32 = ffi.lml_str_eq(tclass, mem.literal("mix"))
            let e_fbm: i32 = ffi.lml_str_eq(tclass, mem.literal("fbm"))
            let e_wrk: i32 = ffi.lml_str_eq(tclass, mem.literal("wrinkled"))
            let e_wnd: i32 = ffi.lml_str_eq(tclass, mem.literal("windy"))
            let e_mrb: i32 = ffi.lml_str_eq(tclass, mem.literal("marble"))
            let e_dot: i32 = ffi.lml_str_eq(tclass, mem.literal("dots"))
            let e_dmx: i32 = ffi.lml_str_eq(tclass, mem.literal("directionmix"))
            let bbil: bool = e_bil != 0
            let bchk: bool = e_chk != 0
            let bscl: bool = e_scl != 0
            let bmix: bool = e_mix != 0
            let bfbm: bool = e_fbm != 0
            let bwrk: bool = e_wrk != 0
            let bwnd: bool = e_wnd != 0
            let bmrb: bool = e_mrb != 0
            let bdot: bool = e_dot != 0
            let bdmx: bool = e_dmx != 0
            let pk4: i32 = if bscl { 4 } else { if bchk { 3 } else { if bbil { 2 } else { 0 } } }
            let pk7: i32 = if bwrk { 7 } else { if bfbm { 6 } else { if bmix { 5 } else { pk4 } } }
            let pk10: i32 = if bdot { 10 } else { if bmrb { 9 } else { if bwnd { 8 } else { pk7 } } }
            let pk: i32 = if bdmx { 11 } else { pk10 }
            if pk >= 2 {
                let pd: usize = ffi.lml_alloc_zero_with_hugepage_hint(layout.PBRT_PROC_TEX_DATA_SIZE as i64)
                if pd == 0 {
                    visit_do_const = true
                } else {
                    render_object_transform(ctx, rgb_state + layout.PBRT_GFX_STATE_TRANSFORM, render_from_texture)
                    mem.copy(pd + layout.PBRT_PROC_TEX_DATA_TEXTURE_FROM_RENDER, render_from_texture + layout.TRANSFORM_INVERSE, layout.SQUARE_MATRIX4_SIZE as i64 as usize)
                    if bbil || bchk || bdot {
                        init_mapping(pl, pd + layout.PBRT_PROC_TEX_DATA_TEXTURE_FROM_RENDER, mapping_kind(pl))
                    }
                    let pd0: usize = pd + layout.PBRT_PROC_TEX_DATA_TEX_A
                    let pd1: usize = pd + layout.PBRT_PROC_TEX_DATA_TEX_B
                    let pd2: usize = pd + layout.PBRT_PROC_TEX_DATA_TEX_C
                    let pd3: usize = pd + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM
                    let pd4: usize = pd + layout.PBRT_PROC_TEX_DATA_C0
                    let pd5: usize = pd + layout.PBRT_PROC_TEX_DATA_C1
                    let pd6: usize = pd + layout.PBRT_PROC_TEX_DATA_V10
                    let pd7: usize = pd + layout.PBRT_PROC_TEX_DATA_V11
                    let pd8: usize = pd + layout.PBRT_PROC_TEX_DATA_P0
                    let pd9: usize = pd + layout.PBRT_PROC_TEX_DATA_P1
                    let pd10: usize = pd + layout.PBRT_PROC_TEX_DATA_P2
                    mem.store_i32(pd0, -1)
                    mem.store_i32(pd1, -1)
                    mem.store_i32(pd2, -1)
                    mem.store_i32(f0, pk)
                    mem.store_usize(f8, pd)
                    var foct: i32 = 0
                    var fom: f32 = 0.0
                    match pk {
                        2 => {
                            // Bilerp stores one optional spectrum texture per corner.
                            mem.store_i32(pd0, spectrum_texture(sc, pl, mem.literal("v00"), -1))
                            mem.store_i32(pd1, spectrum_texture(sc, pl, mem.literal("v01"), -1))
                            mem.store_i32(pd2, spectrum_texture(sc, pl, mem.literal("v10"), -1))
                            mem.store_i32(pd3, spectrum_texture(sc, pl, mem.literal("v11"), -1))
                            let bv00: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("v00"), zero_t)
                            let bv01: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("v01"), one_t)
                            let bv10: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("v10"), zero_t)
                            let bv11: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("v11"), one_t)
                            codec.write_vec3f(pd4, bv00)
                            codec.write_vec3f(pd5, bv01)
                            codec.write_vec3f(pd6, bv10)
                            codec.write_vec3f(pd7, bv11)
                        }
                        3 => {
                            parse_tex_or_rgb(ctx, pl, mem.literal("tex1"), one_t, pd0, pd4)
                            parse_tex_or_rgb(ctx, pl, mem.literal("tex2"), zero_t, pd1, pd5)
                            let cdim: i32 = lexer.pl_get_int(pl, mem.literal("dimension"), 2)
                            mem.store_i32(pd3, cdim)
                        }
                        4 => {
                            parse_tex_or_rgb2(ctx, pl, mem.literal("tex"), mem.literal("tex1"), one_t, pd0, pd4)
                            parse_tex_or_rgb2(ctx, pl, mem.literal("scale"), mem.literal("tex2"), one_t, pd1, pd5)
                            if ffi.lml_str_eq(ttype, mem.literal("float")) != 0 {
                                // Never promote a product that only evaluates to zero.
                                let a = alpha_constant_class(sc, mem.load_i32(pd0), mem.load_f32(pd4))
                                let b = alpha_constant_class(sc, mem.load_i32(pd1), mem.load_f32(pd5))
                                if a == ALPHA_ONE {
                                    mem.store_i32(pd3, b)
                                } else if b == ALPHA_ONE {
                                    mem.store_i32(pd3, a)
                                }
                            }
                        }
                        5 => {
                            parse_tex_or_rgb(ctx, pl, mem.literal("tex1"), zero_t, pd0, pd4)
                            parse_tex_or_rgb(ctx, pl, mem.literal("tex2"), one_t, pd1, pd5)
                            let mta: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_TEXTURES)
                            let mtc: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_TEXTURES)
                            let mtn: usize = lexer.pl_get_tex_name(pl, mem.literal("amount"))
                            let mtid: i32 = name_table_find(mta, mtc, mtn)
                            let mamt: f32 = lexer.pl_get_float(pl, mem.literal("amount"), 0.5 as f32)
                            mem.store_i32(pd2, mtid)
                            mem.store_f32(pd8, mamt)
                        }
                        6 => {
                            foct = lexer.pl_get_int(pl, mem.literal("octaves"), 8)
                            fom = lexer.pl_get_float(pl, mem.literal("roughness"), 0.5 as f32)
                            mem.store_i32(pd3, foct)
                            mem.store_f32(pd8, fom)
                        }
                        7 => {
                            foct = lexer.pl_get_int(pl, mem.literal("octaves"), 8)
                            fom = lexer.pl_get_float(pl, mem.literal("roughness"), 0.5 as f32)
                            mem.store_i32(pd3, foct)
                            mem.store_f32(pd8, fom)
                        }
                        9 => {
                            let moct: i32 = lexer.pl_get_int(pl, mem.literal("octaves"), 8)
                            let mom: f32 = lexer.pl_get_float(pl, mem.literal("roughness"), 0.5 as f32)
                            let msc: f32 = lexer.pl_get_float(pl, mem.literal("scale"), 1.0 as f32)
                            let mvar: f32 = lexer.pl_get_float(pl, mem.literal("variation"), 0.2 as f32)
                            mem.store_i32(pd3, moct)
                            mem.store_f32(pd8, mom)
                            mem.store_f32(pd9, msc)
                            mem.store_f32(pd10, mvar)
                        }
                        10 => {
                            parse_tex_or_rgb(ctx, pl, mem.literal("inside"), one_t, pd0, pd4)
                            parse_tex_or_rgb(ctx, pl, mem.literal("outside"), zero_t, pd1, pd5)
                        }
                        11 => {
                            parse_tex_or_rgb(ctx, pl, mem.literal("tex1"), zero_t, pd0, pd4)
                            parse_tex_or_rgb(ctx, pl, mem.literal("tex2"), one_t, pd1, pd5)
                            let def_dir: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
                            let dm_d0: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("dir"), def_dir)
                            let dm_d1: rec.Vec3f = linalg_shims.mat4_apply_vec(render_from_texture + layout.TRANSFORM_MATRIX, dm_d0)
                            let dm_d: rec.Vec3f = linalg_shims.vec3_normalize(dm_d1)
                            codec.write_vec3f(pd6, dm_d)
                        }
                        _ => {
                        }
                    }
                }
            } else {
                visit_do_const = true
            }
        }
    }
    if visit_do_const {
        let v_curve = new_spectrum_curve(lexer.pl_find(pl, mem.literal("value")), 0, 0)
        mem.store_i32(f0, if v_curve != 0 { 13 } else { 0 })
        mem.store_usize(f8, v_curve)
        let v_cs: usize = literal_rgb_space(pl, mem.literal("value"), rgb_cs)
        mem.store_usize(input_space, v_cs)
        let v_c: rec.Vec3f = lexer.pl_get_vec3(pl, mem.literal("value"), one_t)
        codec.write_vec3f(f2, v_c)
    }
    let tid: i32 = scene.scene_add_texture(sc, tex)
    if tid < 0 && mem.load_i32(f0) == 13 {
        ffi.lml_free(mem.load_usize(f8))
    }
    name_table_put(ctx + layout.PBRT_PARSE_CTX_NAMED_TEXTURES, ctx + layout.PBRT_PARSE_CTX_N_TEXTURES, ctx + layout.PBRT_PARSE_CTX_CAP_TEXTURES, tname, tid)
}

// Search the scene directory before cwd, preserving symlinks and '..'.
// Keep the original Windows handling for drive-qualified paths.
fn resolve_input(dir: usize, raw: usize) -> usize {
    let path = scene.path_join_alloc(dir, raw)
    if path != 0 && ffi.lml_fs_exists(path) == 0 && ffi.lml_path_is_absolute(mem.literal("C:/")) == 0 {
        if ffi.lml_fs_exists(raw) != 0 {
            ffi.lml_free(path)
            return ffi.lml_strdup(raw)
        }
    }
    return path
}

// Preserve built-in names and resolve all other spectral strings as
// files, including names without a suffix. Prefer the root scene directory.
fn parse_params(ctx: usize, lex: usize, pl: usize, arena: usize) {
    let length = mem.stack(8, 8)
    lexer.pl_parse_arena(lex, pl, arena)
    let params = mem.load_usize(pl + layout.PBRT_PARAM_LIST_PARAMS)
    let n = mem.load_i32(pl + layout.PBRT_PARAM_LIST_COUNT)
    var i: i32 = 0
    while i < n {
        let p = params + i as usize * layout.PBRT_PARAM_SIZE
        i = i + 1
        if mem.load_i32(p + layout.PBRT_PARAM_TYPE_KIND) != 8 {
            continue
        }
        let name = mem.load_usize(p + layout.PBRT_PARAM_SVAL)
        if name == 0 || spectrum_data.find_named_spectrum_id(name) >= 0 {
            continue
        }
        let root = mem.load_usize(mem.load_usize(ctx) + layout.PBRT_SCENE_BASE_DIR)
        var path = resolve_input(root, name)
        if path != 0 && ffi.lml_fs_exists(path) == 0 {
            ffi.lml_free(path)
            let local = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR)
            path = scene.path_join_alloc(local, name)
        }
        if path != 0 {
            let buf = image_io.read_entire_file(path, length)
            ffi.lml_free(path)
            if buf != 0 {
                lexer.pl_read_spectrum(p, arena, buf, mem.load_i64(length))
                ffi.lml_free(buf)
            }
        }
    }
}

fn normalize_path(p: usize) -> usize {
    let info: usize = mem.stack(24, 8)
    let len32: i32 = ffi.lml_str_len(p)
    let len_value: i64 = len32 as i64
    let out: usize = ffi.lml_alloc_zero_with_hugepage_hint(len_value + 2)
    if out == 0 {
        return 0
    }
    let c0: u8 = mem.load_u8(p)
    let is_abs: bool = c0 == 47
    var i: i64 = 0
    var olen: i64 = 0
    if is_abs {
        mem.store_u8(out, 47)
        i = 1
        olen = 1
    } else {
        i = 0
        olen = 0
    }
    while !(i >= len_value) {
        let ch: u8 = mem.load_u8(p + i as usize)
        if ch == 47 {
            let i_skip: i64 = i + 1
            i = i_skip
            continue
        }
        var j: i64 = i
        var seg_e: i64 = 0
        loop {
            if j >= len_value {
                seg_e = j
                break
            }
            let jc: u8 = mem.load_u8(p + j as usize)
            if jc == 47 {
                seg_e = j
                break
            }
            let j1: i64 = j + 1
            j = j1
        }
        var visit_append_seg: bool = false
        var visit_seg_skip: bool = false
        let seg_len: i64 = seg_e - i
        var olen_n: i64 = 0
        if seg_len == 1 {
            if ch == 46 {
                visit_seg_skip = true
            } else {
                visit_append_seg = true
            }
        } else {
            if seg_len == 2 {
                let d0_eq: bool = ch == 46
                let c1: u8 = mem.load_u8(p + (i + 1) as usize)
                if d0_eq && (c1 == 46) {
                    let min_len: i64 = if is_abs { 1 } else { 0 }
                    if olen > min_len {
                        var k: i64 = olen
                        var local_prev_s: i64 = 0
                        loop {
                            if !(k > min_len) {
                                local_prev_s = k
                                break
                            }
                            let km1: i64 = k - 1
                            let kc: u8 = mem.load_u8(out + km1 as usize)
                            if kc == 47 {
                                local_prev_s = k
                                break
                            }
                            k = km1
                        }
                        var visit_do_pop: bool = false
                        if (olen - local_prev_s) == 2 {
                            let ps0: u8 = mem.load_u8(out + local_prev_s as usize)
                            let ps1: u8 = mem.load_u8(out + (local_prev_s + 1) as usize)
                            let pdd0: bool = ps0 == 46
                            if pdd0 && (ps1 == 46) {
                                visit_append_seg = true
                            } else {
                                visit_do_pop = true
                            }
                        } else {
                            visit_do_pop = true
                        }
                        // A link redirects '..' to the parent of its target.
                        if visit_do_pop && ffi.lml_path_is_absolute(mem.literal("C:/")) == 0 {
                            mem.store_u8(out + olen as usize, 0)
                            if ffi.lml_fs_stat(out, 0, info, 0) != 1 || mem.load_i32(info) != 2 {
                                visit_append_seg = true
                                visit_do_pop = false
                            }
                        }
                        if visit_do_pop {
                            let trim_sl: bool = local_prev_s > min_len
                            let olen_pop: i64 = if trim_sl { local_prev_s - 1 } else { local_prev_s }
                            olen_n = olen_pop
                        }
                    } else {
                        if is_abs {
                            visit_seg_skip = true
                        } else {
                            visit_append_seg = true
                        }
                    }
                } else {
                    visit_append_seg = true
                }
            } else {
                visit_append_seg = true
            }
        }
        if visit_append_seg {
            var olen_c: i64 = 0
            if olen > 0 {
                let last_c: u8 = mem.load_u8(out + (olen - 1) as usize)
                if last_c != 47 {
                    mem.store_u8(out + olen as usize, 47)
                    let olen_s: i64 = olen + 1
                    olen_c = olen_s
                } else {
                    olen_c = olen
                }
            } else {
                olen_c = olen
            }
            mem.copy(out + olen_c as usize, p + i as usize, seg_len as usize)
            let olen_app: i64 = olen_c + seg_len
            olen_n = olen_app
        }
        if visit_seg_skip {
            olen_n = olen
        }
        i = seg_e
        olen = olen_n
    }
    var fin_len: i64 = 0
    if olen == 0 {
        mem.store_u8(out, 46)
        fin_len = 1
    } else {
        fin_len = olen
    }
    mem.store_u8(out + fin_len as usize, 0)
    return out
}

// Keep the established ao shorthand. An unknown name is diagnosed only
// when the CPU renderer selects the final directive, as in the v4 frontend.
fn integrator_kind(name: usize) -> i32 {
    if ffi.lml_str_eq(name, mem.literal("path")) != 0 {
        return 0
    }
    if ffi.lml_str_eq(name, mem.literal("volpath")) != 0 {
        return 1
    }
    if ffi.lml_str_eq(name, mem.literal("simplepath")) != 0 {
        return 2
    }
    if ffi.lml_str_eq(name, mem.literal("simplevolpath")) != 0 {
        return 3
    }
    if ffi.lml_str_eq(name, mem.literal("ambientocclusion")) != 0 {
        return 4
    }
    if ffi.lml_str_eq(name, mem.literal("lightpath")) != 0 {
        return 5
    }
    if ffi.lml_str_eq(name, mem.literal("randomwalk")) != 0 {
        return 6
    }
    if ffi.lml_str_eq(name, mem.literal("bdpt")) != 0 {
        return 7
    }
    if ffi.lml_str_eq(name, mem.literal("mlt")) != 0 {
        return 8
    }
    if ffi.lml_str_eq(name, mem.literal("sppm")) != 0 {
        return 9
    }
    if ffi.lml_str_eq(name, mem.literal("function")) != 0 {
        return 10
    }
    if ffi.lml_str_eq(name, mem.literal("ao")) != 0 {
        return 4
    }
    return -1
}

fn keep_integrator_text(slot: usize, value: usize) -> bool {
    if value == 0 {
        return true
    }
    let saved: usize = scene.strdup(value)
    mem.store_usize(slot, saved)
    return saved != 0
}

// Sampler and SPPM each have their own optional seed. Keep a presence
// flag, since both zero and the full signed seed range are valid values.
// v4 supplies the final global option only for absent parameters.
fn select_seed(pl: usize, target: usize, present: usize) {
    let source = lexer.pl_get_ints(pl, mem.literal("seed"), 0)
    mem.store_u8(present, (source != 0) as u8)
    if source != 0 {
        mem.store_i32(target, mem.load_i32(source))
    }
}

fn resolve_seeds(ctx: usize, sc: usize) {
    let seed = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_DEFAULT_SEED)
    // Wavefront shadow streams use the global option, even with a sampler-specific seed.
    mem.store_i32(sc + layout.PBRT_SCENE_OPTIONS_SEED, seed)
    if mem.load_u8(ctx + layout.PBRT_PARSE_CTX_HAS_SAMPLER_SEED) == 0 {
        mem.store_i32(sc + layout.PBRT_SCENE_SEED, seed)
    }
    if mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND) == 9 && mem.load_u8(ctx + layout.PBRT_PARSE_CTX_HAS_SPPM_SEED) == 0 {
        mem.store_i32(sc + layout.PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED, seed)
    }
}

// The parameter arena is reset between directives. Own each selected string
// until the next Integrator replaces it or scene_free releases the scene.
fn keep_integrator(sc: usize, kind: i32, name: usize, pl: usize) -> bool {
    scene.clear_integrator_strings(sc)
    if kind < 0 {
        return keep_integrator_text(sc + layout.PBRT_SCENE_INTEGRATOR_NAME, name)
    }
    if kind != 10 {
        return true
    }
    let func = lexer.pl_get_str(pl, mem.literal("function"), mem.literal("step"))
    let output = lexer.pl_get_str(pl, mem.literal("filename"), 0)
    let image = lexer.pl_get_str(pl, mem.literal("imagefilename"), 0)
    if !keep_integrator_text(sc + layout.PBRT_SCENE_FUNCTION_NAME, func) {
        return false
    }
    if !keep_integrator_text(sc + layout.PBRT_SCENE_FUNCTION_OUTPUT, output) {
        return false
    }
    return keep_integrator_text(sc + layout.PBRT_SCENE_FUNCTION_IMAGE, image)
}

// The lexer has consumed the directive. Save its source prefix before
// leaving this input stream, including when it belongs to a nested file.
fn keep_directive_location(slot: usize, path: usize, lex: usize, length: i64) -> bool {
    let cursor = mem.stack(24, 8)
    init_location_cursor(cursor)
    return keep_directive_location_from(slot, path, lex, length, cursor)
}

// A file-local cursor keeps the work linear even with thousands of queued PLYs.
fn init_location_cursor(cursor: usize) {
    mem.store_i64(cursor, 0)
    mem.store_i64(cursor + 8, 1)
    mem.store_i64(cursor + 16, 1)
}

fn keep_directive_location_from(slot: usize, path: usize, lex: usize, length: i64, cursor: usize) -> bool {
    let source = mem.load_usize(lex + layout.PBRT_LEX_BUFFER)
    let start = mem.load_i64(lex + layout.PBRT_LEX_POSITION) - length
    var line = mem.load_i64(cursor + 8)
    var column = mem.load_i64(cursor + 16)
    var i = mem.load_i64(cursor)
    while i < start {
        if mem.load_u8(source + i as usize) == 10 {
            line = line + 1
            column = 1
        } else {
            column = column + 1
        }
        i = i + 1
    }
    mem.store_i64(cursor, i)
    mem.store_i64(cursor + 8, line)
    mem.store_i64(cursor + 16, column)
    let buf = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    ffi.lml_buf_init(buf)
    let name = ffi.lml_buf_push_cstr(buf, path)
    let sep = ffi.lml_buf_push_u8(buf, 58)
    ffi.lml_fmt_i64(buf, line)
    let mid = ffi.lml_buf_push_u8(buf, 58)
    ffi.lml_fmt_i64(buf, column)
    let tail = ffi.lml_buf_push_cstr(buf, mem.literal(": "))
    let end = ffi.lml_buf_push_u8(buf, 0)
    if (name & sep & mid & tail & end) == 0 {
        ffi.lml_buf_free(buf)
        return false
    }
    ffi.lml_free(mem.load_usize(slot))
    mem.store_usize(slot, mem.load_usize(buf + layout.LML_BYTE_BUF_DATA))
    return true
}

fn directive_error(slot: usize, message: usize) {
    let location = mem.load_usize(slot)
    if location != 0 {
        args_log.err_value(location)
    }
    args_log.err_value(message)
}

fn integrator_error(ctx: usize, message: usize) -> i32 {
    directive_error(ctx + layout.PBRT_PARSE_CTX_INTEGRATOR_LOCATION, message)
    return 0
}

// Only the last Integrator directive selects the estimator. Validate its
// original values before command-line sample overrides can hide bad budgets.
fn validate_integrator(ctx: usize, sc: usize) -> i32 {
    let kind = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND)
    if kind == 10 {
        let name = mem.load_usize(sc + layout.PBRT_SCENE_FUNCTION_NAME)
        if scene.function_id(name) < 0 {
            integrator_error(ctx, name)
            args_log.err_value(mem.literal(": function for FunctionIntegrator unknown\n"))
            return 0
        }
        if mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND) == 3 {
            return integrator_error(ctx, mem.literal("\"sobol\" sampler should be replaced with \"paddedsobol\" for the \"function\" integrator.\n"))
        }
    }
    if kind == 9 {
        let radius = mem.load_f32(sc + layout.PBRT_SCENE_EXTRA_FLOAT)
        if !(radius > 0.0 as f32 && radius < mem.f32_from_bits(0x7f800000)) {
            return integrator_error(ctx, mem.literal("SPPM radius must be finite and positive.\n"))
        }
    }
    if kind == 8 {
        if mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH) < 0 {
            return integrator_error(ctx, mem.literal("MLT maxdepth must be nonnegative.\n"))
        }
        if mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT) < 1 {
            return integrator_error(ctx, mem.literal("MLT bootstrapsamples must be positive.\n"))
        }
        if mem.load_i32(sc + layout.PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED) < 1 {
            return integrator_error(ctx, mem.literal("MLT chains must be positive.\n"))
        }
        if mem.load_i32(ctx + layout.PBRT_PARSE_CTX_MLT_MUTATIONS_PER_PIXEL) < 1 {
            return integrator_error(ctx, mem.literal("MLT mutationsperpixel must be positive.\n"))
        }
        let probability = mem.load_f32(sc + layout.PBRT_SCENE_LARGE_STEP_PROBABILITY)
        if !(probability >= 0.0 as f32 && probability <= 1.0 as f32) {
            return integrator_error(ctx, mem.literal("MLT largestepprobability must lie in [0, 1].\n"))
        }
    }
    return 1
}

fn parse_accelerator(sc: usize, name: usize, pl: usize) -> bool {
    let kd: bool = ffi.lml_str_eq(name, mem.literal("kdtree")) != 0
    let method: usize = lexer.pl_get_str(pl, mem.literal("splitmethod"), mem.literal("sah"))
    var kind: i32 = 0
    if kd { kind = 1 } else if ffi.lml_str_eq(name, mem.literal("hlbvh")) != 0 || ffi.lml_str_eq(method, mem.literal("hlbvh")) != 0 { kind = 2 } else if ffi.lml_str_eq(method, mem.literal("equal")) != 0 { kind = 3 } else if ffi.lml_str_eq(method, mem.literal("middle")) != 0 { kind = 4 }
    let limit: i32 = if kd { lexer.pl_get_int(pl, mem.literal("maxprims"), 1) } else { lexer.pl_get_int(pl, mem.literal("maxnodeprims"), 4) }
    let depth: i32 = lexer.pl_get_int(pl, mem.literal("maxdepth"), -1)
    let isect: i32 = lexer.pl_get_int(pl, mem.literal("intersectcost"), 5)
    let traversal: i32 = lexer.pl_get_int(pl, mem.literal("traversalcost"), 1)
    let bonus: f32 = lexer.pl_get_float(pl, mem.literal("emptybonus"), 0.5 as f32)
    return scene.set_accelerator(sc, kind, limit, depth, isect, traversal, bonus)
}

// The lexer also emits a string at EOF without a closing quote. Only
// recover unknown names in complete string tokens. Walk back to the
// opening quote so comments between the directive and the name are ignored.
fn color_space_string_valid(src: usize, start: i64, end: i64) -> bool {
    let last = end - 1
    if mem.load_u8(src + last as usize) != 34 {
        return false
    }
    var pos = last
    while pos >= start {
        let c = mem.load_u8(src + pos as usize)
        var first = pos
        while mem.load_u8(src + (first - 1) as usize) == 92 {
            first = first - 1
        }
        if (pos - first) % 2 != 0 {
            if pos == last || !(c == 34 || c == 39 || c == 98 || c == 102 || c == 110 || c == 114 || c == 116) {
                return false
            }
        } else if c == 0 || c == 10 {
            return false
        } else if c == 34 && pos != last {
            return true
        }
        pos = first - 1
    }
    return false
}

fn parse_stream(ctx: usize, path: usize, depth: i32) -> i32 {
    let bad_resource = mem.stack(8, 8)
    let ply_cursor = mem.stack(24, 8)
    init_location_cursor(ply_cursor)
    let shape_location = mem.stack(8, 8)
    let cs_location = mem.stack(8, 8)
    let imp_saved_st: usize = mem.stack(layout.PBRT_GFX_STATE_SIZE, 16)
    let opt_iv: usize = mem.stack(8, 8)
    let opt_fv: usize = mem.stack(4, 4)
    let flen: usize = mem.stack(8, 8)
    let dec_buf: usize = mem.stack(8, 8)
    let dec_len: usize = mem.stack(8, 8)
    let lex: usize = mem.stack(layout.PBRT_LEX_SIZE, 8)
    let pl: usize = mem.stack(layout.PBRT_PARAM_LIST_SIZE, 8)
    let xf: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let arr_cnt: usize = mem.stack(4, 4)
    let bad_p: bool = path == 0
    let bad_d0: bool = depth < 0
    if bad_p || (bad_d0 || (depth >= 64)) {
        return 0
    }
    let norm_path: usize = normalize_path(path)
    let cmp_path: usize = if norm_path != 0 { norm_path } else { path }
    var ci: i32 = 0
    var exit_cyc_loop: i32 = 0
    loop {
        if ci >= depth {
            exit_cyc_loop = 0
            break
        }
        let cp_slot: usize = ctx + layout.PBRT_PARSE_CTX_INCLUDE_PATHS + ci as i64 as usize * 8
        let local_prev_p: usize = mem.load_usize(cp_slot)
        if local_prev_p != 0 {
            let same_p: i32 = ffi.lml_str_eq(local_prev_p, cmp_path)
            if same_p != 0 {
                exit_cyc_loop = 1
                break
            }
        }
        let ci1: i32 = ci + 1
        ci = ci1
    }
    if exit_cyc_loop != 0 {
        args_log.err_value(path)
        args_log.err_value(mem.literal(": recursive Include of file\n"))
        ffi.lml_free(norm_path)
        return 0
    }
    let raw_buf: usize = image_io.read_entire_file(path, flen)
    if raw_buf != 0 {
        var visit_init_lex: bool = false
        let raw_len: i64 = mem.load_i64(flen)
        var buf: usize = 0
        var len_value: i64 = 0
        if raw_len >= 18 {
            let gz_b0: u8 = mem.load_u8(raw_buf)
            let gz_b1: u8 = mem.load_u8(raw_buf + 1)
            let is_1f: bool = gz_b0 == 31
            if is_1f && (gz_b1 == 139) {
                mem.store_usize(dec_buf, 0)
                mem.store_i64(dec_len, 0)
                let gz_ok: i32 = ffi.lml_gzip_decompress_capped_alloc(raw_buf, raw_len, 2147483648, dec_buf, dec_len)
                ffi.lml_free(raw_buf)
                if gz_ok != 0 {
                    let dbuf: usize = mem.load_usize(dec_buf)
                    let dlen: i64 = mem.load_i64(dec_len)
                    if dbuf != 0 {
                        buf = dbuf
                        len_value = dlen
                        visit_init_lex = true
                    }
                }
            } else {
                buf = raw_buf
                len_value = raw_len
                visit_init_lex = true
            }
        } else {
            buf = raw_buf
            len_value = raw_len
            visit_init_lex = true
        }
        if visit_init_lex {
            let inc_slot: usize = ctx + layout.PBRT_PARSE_CTX_INCLUDE_PATHS + depth as i64 as usize * 8
            mem.store_usize(inc_slot, cmp_path)
            lexer.lex_init(lex, buf, len_value)
            let cdir_p: usize = ctx + layout.PBRT_PARSE_CTX_CURRENT_DIR
            let old_dir: usize = mem.load_usize(cdir_p)
            let cur_file_dir: usize = scene.path_dirname_alloc(path)
            let is_top: bool = depth == 0
            if is_top || (old_dir == 0) {
                mem.store_usize(cdir_p, cur_file_dir)
            }
            let sc: usize = mem.load_usize(ctx)
            let arena: usize = ctx + layout.PBRT_PARSE_CTX_PARAM_ARENA
            var exit_tok_loop: i32 = 0
            var inc_fn: usize = 0
            loop {
                let k: i32 = lexer.lex_peek(lex)
                if k == 0 {
                    exit_tok_loop = 0
                    break
                }
                if k == 1 {
                    var visit_reset_arena: bool = false
                    let dir: usize = lexer.lex_str(lex)
                    lexer.lex_consume(lex)
                    let d0: u8 = mem.load_u8(dir)
                    match d0 as i8 {
                        83 => {
                            let e_sh: i32 = ffi.lml_str_eq(dir, mem.literal("Shape"))
                            if e_sh != 0 {
                                let shape_start = mem.load_i64(lex + layout.PBRT_LEX_POSITION) - 5
                                let sh_s: usize = consume_string_arena(lex, arena)
                                parse_params(ctx, lex, pl, arena)
                                if sh_s != 0 {
                                    let length = mem.load_i64(lex + layout.PBRT_LEX_POSITION) - shape_start
                                    if !validate_mesh_indices(sh_s, pl, path, lex, length) {
                                        exit_tok_loop = 1
                                        break
                                    }
                                    mem.store_usize(bad_resource, 0)
                                    let before = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_PLY)
                                    handle_shape(ctx, sh_s, pl, bad_resource)
                                    let failed_name = mem.load_usize(bad_resource)
                                    if failed_name != 0 {
                                        mem.store_usize(shape_location, 0)
                                        keep_directive_location(shape_location, path, lex, length)
                                        let is_ply = ffi.lml_str_eq(sh_s, mem.literal("plymesh")) != 0
                                        let message = if is_ply { mem.literal("Cannot read PLY file ") } else { mem.literal("Cannot read bilinearmesh emissionfilename ") }
                                        directive_error(shape_location, message)
                                        ffi.lml_free(mem.load_usize(shape_location))
                                        args_log.err_value(failed_name)
                                        args_log.err_value(mem.literal("\n"))
                                        exit_tok_loop = 1
                                        break
                                    }
                                    if mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_PLY) > before {
                                        // Save the location before returning from a nested Include or Import.
                                        let queue = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_PLY_QUEUE)
                                        let slot = queue + before as usize * layout.DEFERRED_PLY_SIZE + layout.DEFERRED_PLY_LOCATION
                                        if !keep_directive_location_from(slot, path, lex, length, ply_cursor) {
                                            exit_tok_loop = 1
                                            break
                                        }
                                    }
                                    visit_reset_arena = true
                                } else {
                                    visit_reset_arena = true
                                }
                            } else {
                                let e_sc: i32 = ffi.lml_str_eq(dir, mem.literal("Scale"))
                                if e_sc != 0 {
                                    let sx: f32 = lexer.lex_next_f32(lex)
                                    let sy: f32 = lexer.lex_next_f32(lex)
                                    let sz: f32 = lexer.lex_next_f32(lex)
                                    linalg_shims.xform_scale(sx, sy, sz, xf)
                                    // The scale constructor substitutes identity for zero axes
                                    // and for finite values whose reciprocals overflow.
                                    if mem.load_f32(xf) != sx || mem.load_f32(xf + 20) != sy || mem.load_f32(xf + 40) != sz {
                                        invalid_inverse(ctx, xf)
                                    }
                                    ctm_concat(ctx, xf)
                                    continue
                                }
                                let e_sa: i32 = ffi.lml_str_eq(dir, mem.literal("Sampler"))
                                if e_sa == 0 {
                                    continue
                                }
                                let st_s: usize = consume_string_arena(lex, arena)
                                parse_params(ctx, lex, pl, arena)
                                let e1: i32 = ffi.lml_str_eq(st_s, mem.literal("independent"))
                                let e1b: i32 = ffi.lml_str_eq(st_s, mem.literal("random"))
                                let e2: i32 = ffi.lml_str_eq(st_s, mem.literal("halton"))
                                let e3: i32 = ffi.lml_str_eq(st_s, mem.literal("sobol"))
                                let e4: i32 = ffi.lml_str_eq(st_s, mem.literal("paddedsobol"))
                                let e5: i32 = ffi.lml_str_eq(st_s, mem.literal("pmj02bn"))
                                let e6: i32 = ffi.lml_str_eq(st_s, mem.literal("stratified"))
                                let b1: bool = (e1 | e1b) != 0
                                let b2: bool = e2 != 0
                                let b3: bool = e3 != 0
                                let b4: bool = e4 != 0
                                let b5: bool = e5 != 0
                                let b6: bool = e6 != 0
                                let sk3: i32 = if b3 { 3 } else { if b2 { 2 } else { b1 as i32 } }
                                let sk6: i32 = if b6 { 6 } else { if b5 { 5 } else { if b4 { 4 } else { sk3 } } }
                                let sc_spp: usize = sc + layout.PBRT_SCENE_SPP
                                let sc_seed: usize = sc + layout.PBRT_SCENE_SEED
                                mem.store_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND, sk6)
                                let sam_pixel_spp: i32 = lexer.pl_get_int(pl, mem.literal("pixelsamples"), if b1 { 4 } else { 16 })
                                let sam_xs: i32 = lexer.pl_get_int(pl, mem.literal("xsamples"), 4)
                                let sam_ys: i32 = lexer.pl_get_int(pl, mem.literal("ysamples"), 4)
                                let sam_jitter: i32 = lexer.pl_get_int(pl, mem.literal("jitter"), 1)
                                let sam_no_jitter_i: i32 = (sam_jitter == 0) as i32
                                let sam_cells64: i64 = sam_xs as u32 as i64 * sam_ys as u32 as i64
                                let sam_bad_strat: bool = b6 && ((sam_cells64 - 1) as u64 >= 1073741824 as u64)
                                let spp: i32 = if b6 { sam_cells64 as i32 } else { sam_pixel_spp }
                                let sam_grid_x: i32 = if b6 { sam_xs } else { 0 }
                                let sam_default_rand: usize = if b2 { mem.literal("permutedigits") } else { mem.literal("fastowen") }
                                let sam_random: usize = lexer.pl_get_str(pl, mem.literal("randomization"), sam_default_rand)
                                let sam_is_raw: i32 = ffi.lml_str_eq(sam_random, mem.literal("none"))
                                let sam_is_perm: i32 = ffi.lml_str_eq(sam_random, mem.literal("permutedigits"))
                                let sam_is_fast: i32 = ffi.lml_str_eq(sam_random, mem.literal("fastowen"))
                                let sam_is_owen: i32 = ffi.lml_str_eq(sam_random, mem.literal("owen"))
                                let sam_raw_mode: bool = sam_is_raw != 0
                                let sam_perm_mode: bool = sam_is_perm != 0
                                let sam_fast_mode: bool = sam_is_fast != 0
                                let sam_r2: i32 = if sam_fast_mode { 2 } else { if sam_is_owen != 0 { 3 } else { -1 } }
                                let sam_rmode: i32 = if sam_raw_mode { 0 } else { if sam_perm_mode { 1 } else { sam_r2 } }
                                let sam_unknown_mode: bool = sam_rmode < 0
                                let sam_bad_random: bool = sam_unknown_mode || (b2 && sam_fast_mode)
                                let sam_bad_qmc: bool = if (b1 || b6) || b5 { false } else { sam_bad_random }
                                if sam_bad_strat || sam_bad_qmc {
                                    exit_tok_loop = 7
                                    break
                                }
                                mem.store_i32(sc + layout.PBRT_SCENE_RANDOMIZATION, sam_rmode)
                                mem.store_i32(sc + layout.PBRT_SCENE_GRID_WIDTH, sam_grid_x)
                                mem.store_i32(sc + layout.PBRT_SCENE_DISABLE_STRATIFIED_JITTER, sam_no_jitter_i)
                                mem.store_i32(sc_spp, spp)
                                select_seed(pl, sc_seed, ctx + layout.PBRT_PARSE_CTX_HAS_SAMPLER_SEED)
                                visit_reset_arena = true
                            }
                        }
                        65 => {
                            let e_ab: i32 = ffi.lml_str_eq(dir, mem.literal("AttributeBegin"))
                            if e_ab != 0 {
                                let spp_ab: usize = ctx + layout.PBRT_PARSE_CTX_GRAPHICS_DEPTH
                                let sp_ab: i32 = mem.load_i32(spp_ab)
                                if !(sp_ab < 63) {
                                    exit_tok_loop = 1
                                    break
                                }
                                let sp_ab1: i32 = sp_ab + 1
                                let src_s: usize = ctx + layout.PBRT_PARSE_CTX_GRAPHICS_STACK + sp_ab as i64 as usize * layout.PBRT_GFX_STATE_SIZE
                                let dst_s: usize = ctx + layout.PBRT_PARSE_CTX_GRAPHICS_STACK + sp_ab1 as i64 as usize * layout.PBRT_GFX_STATE_SIZE
                                mem.copy(dst_s, src_s, layout.PBRT_GFX_STATE_SIZE as i64 as usize)
                                mem.store_i32(spp_ab, sp_ab1)
                                continue
                            }
                            let e_ae: i32 = ffi.lml_str_eq(dir, mem.literal("AttributeEnd"))
                            if e_ae != 0 {
                                let spp_ae: usize = ctx + layout.PBRT_PARSE_CTX_GRAPHICS_DEPTH
                                let sp_ae: i32 = mem.load_i32(spp_ae)
                                let can_pop: bool = sp_ae > 0
                                mem.store_i32(spp_ae, if can_pop { sp_ae - 1 } else { 0 })
                                continue
                            }
                            let e_al: i32 = ffi.lml_str_eq(dir, mem.literal("AreaLightSource"))
                            if e_al != 0 {
                                consume_string_arena(lex, arena)
                                parse_params(ctx, lex, pl, arena)
                                let al_ok: bool = parse_area_light_source(ctx, pl)
                                if !al_ok {
                                    exit_tok_loop = 1
                                    break
                                }
                                visit_reset_arena = true
                            } else {
                                let e_ac: i32 = ffi.lml_str_eq(dir, mem.literal("Accelerator"))
                                if e_ac != 0 {
                                    let ac_s: usize = consume_string_arena(lex, arena)
                                    parse_params(ctx, lex, pl, arena)
                                    if !parse_accelerator(sc, ac_s, pl) {
                                        exit_tok_loop = 1
                                        break
                                    }
                                    visit_reset_arena = true
                                } else {
                                    let e_ax: i32 = ffi.lml_str_eq(dir, mem.literal("ActiveTransform"))
                                    if e_ax != 0 {
                                        let ax_k: i32 = lexer.lex_peek(lex)
                                        if ax_k != 1 {
                                            exit_tok_loop = 6
                                            break
                                        }
                                        let ax_s: usize = lexer.lex_str(lex)
                                        let ax_all: i32 = ffi.lml_str_eq(ax_s, mem.literal("All"))
                                        let ax_st: i32 = ffi.lml_str_eq(ax_s, mem.literal("StartTime"))
                                        let ax_et: i32 = ffi.lml_str_eq(ax_s, mem.literal("EndTime"))
                                        let ba_all: bool = ax_all != 0
                                        let ba_st: bool = ax_st != 0
                                        let ba_et: bool = ax_et != 0
                                        let ax_bits: i32 = if ba_all { 3 } else { if ba_et { 2 } else { ba_st as i32 } }
                                        if ax_bits == 0 {
                                            exit_tok_loop = 6
                                            break
                                        }
                                        let st_ax: usize = cur_state(ctx)
                                        mem.store_i32(st_ax + layout.PBRT_GFX_STATE_ACTIVE_TRANSFORMS, ax_bits)
                                        lexer.lex_consume(lex)
                                        continue
                                    }
                                    let e_at: i32 = ffi.lml_str_eq(dir, mem.literal("Attribute"))
                                    if e_at == 0 {
                                        continue
                                    }
                                    let sk_k: i32 = lexer.lex_peek(lex)
                                    if sk_k == 2 {
                                        lexer.lex_consume(lex)
                                    }
                                    parse_params(ctx, lex, pl, arena)
                                    visit_reset_arena = true
                                }
                            }
                        }
                        84 => {
                            let e_xf: i32 = ffi.lml_str_eq(dir, mem.literal("Transform"))
                            if e_xf != 0 {
                                parse_matrix16(ctx, lex, xf)
                                let st_xf: usize = cur_state(ctx)
                                let xf_bits: i32 = mem.load_i32(st_xf + layout.PBRT_GFX_STATE_ACTIVE_TRANSFORMS)
                                if (xf_bits & 1) != 0 {
                                    mem.copy(st_xf + layout.PBRT_GFX_STATE_TRANSFORM, xf, layout.TRANSFORM_SIZE as i64 as usize)
                                }
                                if !((xf_bits & 2) != 0) {
                                    continue
                                }
                                mem.copy(st_xf + layout.PBRT_GFX_STATE_END_TRANSFORM, xf, layout.TRANSFORM_SIZE as i64 as usize)
                                continue
                            }
                            let e_tr: i32 = ffi.lml_str_eq(dir, mem.literal("Translate"))
                            if e_tr != 0 {
                                let tx: f32 = lexer.lex_next_f32(lex)
                                let ty: f32 = lexer.lex_next_f32(lex)
                                let tz: f32 = lexer.lex_next_f32(lex)
                                let tv: rec.Vec3f = linalg_shims.vec3_make(tx, ty, tz)
                                linalg_shims.xform_translate(tv, xf)
                                ctm_concat(ctx, xf)
                                continue
                            }
                            let e_tb: i32 = ffi.lml_str_eq(dir, mem.literal("TransformBegin"))
                            if e_tb != 0 {
                                let xsp_p: usize = ctx + layout.PBRT_PARSE_CTX_TRANSFORM_DEPTH
                                let xsp: i32 = mem.load_i32(xsp_p)
                                if !(xsp < 64) {
                                    exit_tok_loop = 1
                                    break
                                }
                                let st_tb: usize = cur_state(ctx)
                                let bits_tb: i32 = mem.load_i32(st_tb + layout.PBRT_GFX_STATE_ACTIVE_TRANSFORMS)
                                let x64: i64 = xsp as i64
                                let xdst: usize = ctx + layout.PBRT_PARSE_CTX_TRANSFORM_STACK + x64 as usize * layout.TRANSFORM_SIZE
                                let xedst: usize = ctx + layout.PBRT_PARSE_CTX_TRANSFORM_END_STACK + x64 as usize * layout.TRANSFORM_SIZE
                                mem.copy(xdst, st_tb + layout.PBRT_GFX_STATE_TRANSFORM, layout.TRANSFORM_SIZE as i64 as usize)
                                mem.copy(xedst, st_tb + layout.PBRT_GFX_STATE_END_TRANSFORM, layout.TRANSFORM_SIZE as i64 as usize)
                                mem.store_i32(ctx + layout.PBRT_PARSE_CTX_ACTIVE_TRANSFORMS + x64 as usize * 4, bits_tb)
                                mem.store_i32(xsp_p, xsp + 1)
                                continue
                            }
                            let e_te: i32 = ffi.lml_str_eq(dir, mem.literal("TransformEnd"))
                            if e_te != 0 {
                                let xsp_e: usize = ctx + layout.PBRT_PARSE_CTX_TRANSFORM_DEPTH
                                let xse: i32 = mem.load_i32(xsp_e)
                                if !(xse > 0) {
                                    continue
                                }
                                let xse1: i32 = xse - 1
                                mem.store_i32(xsp_e, xse1)
                                let xe64: i64 = xse1 as i64
                                let xsrc: usize = ctx + layout.PBRT_PARSE_CTX_TRANSFORM_STACK + xe64 as usize * layout.TRANSFORM_SIZE
                                let xesrc: usize = ctx + layout.PBRT_PARSE_CTX_TRANSFORM_END_STACK + xe64 as usize * layout.TRANSFORM_SIZE
                                let st_te: usize = cur_state(ctx)
                                let bits_te: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_ACTIVE_TRANSFORMS + xe64 as usize * 4)
                                mem.copy(st_te + layout.PBRT_GFX_STATE_TRANSFORM, xsrc, layout.TRANSFORM_SIZE as i64 as usize)
                                mem.copy(st_te + layout.PBRT_GFX_STATE_END_TRANSFORM, xesrc, layout.TRANSFORM_SIZE as i64 as usize)
                                mem.store_i32(st_te + layout.PBRT_GFX_STATE_ACTIVE_TRANSFORMS, bits_te)
                                continue
                            }
                            let e_tx: i32 = ffi.lml_str_eq(dir, mem.literal("Texture"))
                            if e_tx == 0 {
                                let e_tt: i32 = ffi.lml_str_eq(dir, mem.literal("TransformTimes"))
                                if e_tt == 0 {
                                    continue
                                }
                                let xft0: f32 = lexer.lex_next_f32(lex)
                                let xft1: f32 = lexer.lex_next_f32(lex)
                                mem.store_f32(ctx + layout.PBRT_PARSE_CTX_TRANSFORM_START_TIME, xft0)
                                mem.store_f32(ctx + layout.PBRT_PARSE_CTX_TRANSFORM_END_TIME, xft1)
                                continue
                            }
                            let tname: usize = consume_string_arena(lex, arena)
                            let ttype: usize = consume_string_arena(lex, arena)
                            let tcls: usize = consume_string_arena(lex, arena)
                            parse_params(ctx, lex, pl, arena)
                            let ok_tx: bool = tname != 0
                            if ok_tx && (tcls != 0) {
                                handle_texture(ctx, tname, ttype, tcls, pl)
                                visit_reset_arena = true
                            } else {
                                visit_reset_arena = true
                            }
                        }
                        77 => {
                            let e_mt: i32 = ffi.lml_str_eq(dir, mem.literal("Material"))
                            if e_mt != 0 {
                                let mt_s: usize = consume_string_arena(lex, arena)
                                parse_params(ctx, lex, pl, arena)
                                if mt_s != 0 {
                                    let mid_m: i32 = build_material(ctx, mt_s, pl)
                                    let st_m: usize = cur_state(ctx)
                                    mem.store_i32(st_m + layout.PBRT_GFX_STATE_MATERIAL_ID, mid_m)
                                    visit_reset_arena = true
                                } else {
                                    visit_reset_arena = true
                                }
                            } else {
                                let e_mnm: i32 = ffi.lml_str_eq(dir, mem.literal("MakeNamedMaterial"))
                                if e_mnm != 0 {
                                    let mname: usize = consume_string_arena(lex, arena)
                                    parse_params(ctx, lex, pl, arena)
                                    let mtype: usize = lexer.pl_get_str(pl, mem.literal("type"), mem.literal("diffuse"))
                                    if mname != 0 {
                                        let mid_n: i32 = build_material(ctx, mtype, pl)
                                        name_table_put(ctx + layout.PBRT_PARSE_CTX_NAMED_MATERIALS, ctx + layout.PBRT_PARSE_CTX_N_MATERIALS, ctx + layout.PBRT_PARSE_CTX_CAP_MATERIALS, mname, mid_n)
                                        visit_reset_arena = true
                                    } else {
                                        visit_reset_arena = true
                                    }
                                } else {
                                    let e_mi: i32 = ffi.lml_str_eq(dir, mem.literal("MediumInterface"))
                                    if e_mi != 0 {
                                        let mi1: usize = consume_string_arena(lex, arena)
                                        let mi2: usize = consume_string_arena(lex, arena)
                                        let ma_med: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_MEDIA)
                                        let mc_med: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_MEDIA)
                                        let id_in: i32 = name_table_find(ma_med, mc_med, mi1)
                                        let id_out: i32 = name_table_find(ma_med, mc_med, mi2)
                                        let st_mi: usize = cur_state(ctx)
                                        mem.store_i32(st_mi + layout.PBRT_GFX_STATE_INSIDE_MEDIUM, id_in)
                                        mem.store_i32(st_mi + layout.PBRT_GFX_STATE_OUTSIDE_MEDIUM, id_out)
                                        visit_reset_arena = true
                                    } else {
                                        let e_mm: i32 = ffi.lml_str_eq(dir, mem.literal("MakeNamedMedium"))
                                        if e_mm == 0 {
                                            continue
                                        }
                                        let med_name: usize = consume_string_arena(lex, arena)
                                        let med_start = mem.load_i64(lex + layout.PBRT_LEX_POSITION)
                                        parse_params(ctx, lex, pl, arena)
                                        if med_name != 0 {
                                            if !validate_cloud_params(pl, path, lex, med_start) {
                                                exit_tok_loop = 1
                                                break
                                            }
                                            handle_make_medium(ctx, med_name, pl)
                                            visit_reset_arena = true
                                        } else {
                                            visit_reset_arena = true
                                        }
                                    }
                                }
                            }
                        }
                        78 => {
                            let e_nm: i32 = ffi.lml_str_eq(dir, mem.literal("NamedMaterial"))
                            if e_nm == 0 {
                                continue
                            }
                            let nm_s: usize = consume_string_arena(lex, arena)
                            let ma_arr: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_MATERIALS)
                            let ma_cnt: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_MATERIALS)
                            let fmid: i32 = name_table_find(ma_arr, ma_cnt, nm_s)
                            if fmid >= 0 {
                                let st_nm: usize = cur_state(ctx)
                                mem.store_i32(st_nm + layout.PBRT_GFX_STATE_MATERIAL_ID, fmid)
                                visit_reset_arena = true
                            } else {
                                visit_reset_arena = true
                            }
                        }
                        79 => {
                            let e_oi: i32 = ffi.lml_str_eq(dir, mem.literal("ObjectInstance"))
                            if e_oi != 0 {
                                let iname: usize = consume_string_arena(lex, arena)
                                parse_params(ctx, lex, pl, arena)
                                let cp_oi: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_PROTO)
                                let not_in_p: bool = cp_oi == 0
                                if not_in_p && (iname != 0) {
                                    let proto_f: usize = scene.scene_find_proto(sc, iname)
                                    if proto_f != 0 {
                                        register_instance(ctx, 0, proto_f, false)
                                        visit_reset_arena = true
                                    } else {
                                        visit_reset_arena = true
                                    }
                                } else {
                                    visit_reset_arena = true
                                }
                            } else {
                                let e_ob: i32 = ffi.lml_str_eq(dir, mem.literal("ObjectBegin"))
                                if e_ob != 0 {
                                    let oname: usize = consume_string_arena(lex, arena)
                                    parse_params(ctx, lex, pl, arena)
                                    let spp_ob: usize = ctx + layout.PBRT_PARSE_CTX_GRAPHICS_DEPTH
                                    let sp_ob: i32 = mem.load_i32(spp_ob)
                                    if !(sp_ob < 63) {
                                        exit_tok_loop = 1
                                        break
                                    }
                                    let sp_ob1: i32 = sp_ob + 1
                                    let ob_src: usize = ctx + layout.PBRT_PARSE_CTX_GRAPHICS_STACK + sp_ob as i64 as usize * layout.PBRT_GFX_STATE_SIZE
                                    let ob_dst: usize = ctx + layout.PBRT_PARSE_CTX_GRAPHICS_STACK + sp_ob1 as i64 as usize * layout.PBRT_GFX_STATE_SIZE
                                    mem.copy(ob_dst, ob_src, layout.PBRT_GFX_STATE_SIZE as i64 as usize)
                                    mem.store_i32(spp_ob, sp_ob1)
                                    let ob_p: usize = ctx + layout.PBRT_PARSE_CTX_IN_OBJECT_DEF
                                    let ob_v: i32 = mem.load_i32(ob_p)
                                    mem.store_i32(ob_p, ob_v + 1)
                                    let ob_top: bool = ob_v == 0
                                    if ob_top && (oname != 0) {
                                        let new_pr: usize = scene.scene_begin_proto(sc, oname)
                                        mem.store_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_PROTO, new_pr)
                                        visit_reset_arena = true
                                    } else {
                                        visit_reset_arena = true
                                    }
                                } else {
                                    let e_oe: i32 = ffi.lml_str_eq(dir, mem.literal("ObjectEnd"))
                                    if e_oe != 0 {
                                        let oe_p: usize = ctx + layout.PBRT_PARSE_CTX_IN_OBJECT_DEF
                                        let oe_v: i32 = mem.load_i32(oe_p)
                                        if !(oe_v > 0) {
                                            continue
                                        }
                                        let oe_v1: i32 = oe_v - 1
                                        mem.store_i32(oe_p, oe_v1)
                                        if oe_v1 == 0 {
                                            mem.store_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_PROTO, 0)
                                        }
                                        let spp_oe: usize = ctx + layout.PBRT_PARSE_CTX_GRAPHICS_DEPTH
                                        let sp_oe: i32 = mem.load_i32(spp_oe)
                                        let can_pop_oe: bool = sp_oe > 0
                                        mem.store_i32(spp_oe, if can_pop_oe { sp_oe - 1 } else { 0 })
                                        continue
                                    }
                                    let e_op: i32 = ffi.lml_str_eq(dir, mem.literal("Option"))
                                    if e_op == 0 {
                                        continue
                                    }
                                    let opt_name: usize = consume_string_arena(lex, arena)
                                    if opt_name == 0 {
                                        exit_tok_loop = 1
                                        break
                                    }
                                    normalize_option(opt_name)
                                    let opt_p: i32 = ffi.lml_str_eq(opt_name, mem.literal("disablepixeljitter"))
                                    let opt_w: i32 = ffi.lml_str_eq(opt_name, mem.literal("disablewavelengthjitter"))
                                    let opt_tf_i: i32 = ffi.lml_str_eq(opt_name, mem.literal("disabletexturefiltering"))
                                    let opt_fd_i: i32 = ffi.lml_str_eq(opt_name, mem.literal("forcediffuse"))
                                    let opt_px: bool = opt_p != 0
                                    let opt_wl: bool = opt_w != 0
                                    let opt_dtf_b: bool = opt_tf_i != 0
                                    let opt_fd_b: bool = opt_fd_i != 0
                                    let opt_k0: bool = opt_px || opt_wl
                                    let opt_known: bool = opt_k0 || (opt_dtf_b || opt_fd_b)
                                    let opt_kind: i32 = lexer.lex_peek(lex)
                                    if opt_known {
                                        if opt_kind != 1 {
                                            exit_tok_loop = 5
                                            break
                                        }
                                        let opt_value: usize = lexer.lex_str(lex)
                                        let opt_t: i32 = ffi.lml_str_eq(opt_value, mem.literal("true"))
                                        let opt_f: i32 = ffi.lml_str_eq(opt_value, mem.literal("false"))
                                        if !((opt_t | opt_f) != 0) {
                                            exit_tok_loop = 5
                                            break
                                        }
                                        let ob2: i32 = if opt_dtf_b { 4 } else { if opt_wl { 2 } else { opt_px as i32 } }
                                        let opt_bit: i32 = if opt_fd_b { 8 } else { ob2 }
                                        let opt_set: bool = opt_t != 0
                                        let opt_ptr: usize = sc + layout.PBRT_SCENE_DISABLED_JITTER_MASK
                                        let opt_old: i32 = mem.load_i32(opt_ptr)
                                        let opt_off: i32 = opt_old & (opt_bit ^ - 1)
                                        mem.store_i32(opt_ptr, if opt_set { opt_old | opt_bit } else { opt_off })
                                        lexer.lex_consume(lex)
                                        visit_reset_arena = true
                                    } else {
                                        let opt_rcs_i: i32 = ffi.lml_str_eq(opt_name, mem.literal("rendercoordsys"))
                                        if opt_rcs_i != 0 {
                                            let rcs_mode = render_space_for_name(consume_string_arena(lex, arena))
                                            if rcs_mode < 0 {
                                                exit_tok_loop = 4
                                                break
                                            }
                                            mem.store_i32(ctx + layout.PBRT_PARSE_CTX_RENDER_SPACE, rcs_mode)
                                            visit_reset_arena = true
                                        } else {
                                            let opt_sd_i: i32 = ffi.lml_str_eq(opt_name, mem.literal("seed"))
                                            if opt_sd_i != 0 {
                                                if opt_kind != 1 {
                                                    exit_tok_loop = 3
                                                    break
                                                }
                                                let sd_s: usize = lexer.lex_str(lex)
                                                mem.store_i64(opt_iv, 0)
                                                let sd_ok: i32 = ffi.lml_parse_i64(sd_s, 0, opt_iv)
                                                if sd_ok == 0 {
                                                    exit_tok_loop = 3
                                                    break
                                                }
                                                let sd_v64: i64 = mem.load_i64(opt_iv)
                                                let sd_v32: i32 = sd_v64 as i32
                                                mem.store_i32(ctx + layout.PBRT_PARSE_CTX_DEFAULT_SEED, sd_v32)
                                                lexer.lex_consume(lex)
                                                visit_reset_arena = true
                                            } else {
                                                let opt_des_i: i32 = ffi.lml_str_eq(opt_name, mem.literal("displacementedgescale"))
                                                if opt_des_i != 0 {
                                                    if opt_kind != 1 {
                                                        exit_tok_loop = 3
                                                        break
                                                    }
                                                    let des_s: usize = lexer.lex_str(lex)
                                                    mem.store_f32(opt_fv, 1.0 as f32)
                                                    let des_ok: i32 = ffi.lml_parse_f32(des_s, 0, opt_fv)
                                                    if des_ok == 0 {
                                                        exit_tok_loop = 3
                                                        break
                                                    }
                                                    let des_v: f32 = mem.load_f32(opt_fv)
                                                    let des_pos: bool = des_v > 0.0 as f32
                                                    if des_pos && (des_v < mem.f32_from_bits(0x7f800000)) {
                                                        mem.store_f32(ctx + layout.PBRT_PARSE_CTX_DISPLACEMENT_EDGE_SCALE, des_v)
                                                    }
                                                    lexer.lex_consume(lex)
                                                    visit_reset_arena = true
                                                } else {
                                                    if opt_kind == 0 {
                                                        exit_tok_loop = 1
                                                        break
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        67 => {
                            let e_cxf: i32 = ffi.lml_str_eq(dir, mem.literal("ConcatTransform"))
                            if e_cxf != 0 {
                                parse_matrix16(ctx, lex, xf)
                                ctm_concat(ctx, xf)
                                continue
                            }
                            let e_cam: i32 = ffi.lml_str_eq(dir, mem.literal("Camera"))
                            if e_cam != 0 {
                                if !keep_directive_location(ctx + layout.PBRT_PARSE_CTX_CAMERA_LOCATION, path, lex, 6) {
                                    exit_tok_loop = 1
                                    break
                                }
                                let cam_t: usize = consume_string_arena(lex, arena)
                                parse_params(ctx, lex, pl, arena)
                                if mem.load_i32(ctx + layout.PBRT_PARSE_CTX_IN_WORLD) != 0 {
                                    exit_tok_loop = 1
                                    break
                                }
                                read_camera_parameters(ctx, cam_t, pl)
                                if !snapshot_render_space(ctx, cur_state(ctx)) {
                                    exit_tok_loop = 1
                                    break
                                }
                                visit_reset_arena = true
                            } else {
                                let e_cs: i32 = ffi.lml_str_eq(dir, mem.literal("ColorSpace"))
                                if e_cs != 0 {
                                    let cs_pos = mem.load_i64(lex + layout.PBRT_LEX_POSITION)
                                    if lexer.lex_peek(lex) != 2 {
                                        continue
                                    }
                                    let cs_name = consume_string_arena(lex, arena)
                                    if cs_name == 0 {
                                        exit_tok_loop = 1
                                        break
                                    }
                                    let cs_named = spectrum.colorspace_get_named(cs_name)
                                    if cs_named != 0 {
                                        mem.store_usize(cur_state(ctx) + layout.PBRT_GFX_STATE_RGB_SPACE, cs_named)
                                    } else {
                                        let cs_end = mem.load_i64(lex + layout.PBRT_LEX_POSITION)
                                        let src = mem.load_usize(lex + layout.PBRT_LEX_BUFFER)
                                        if !color_space_string_valid(src, cs_pos, cs_end) {
                                            exit_tok_loop = 1
                                            break
                                        }
                                        mem.store_usize(cs_location, 0)
                                        keep_directive_location_from(cs_location, path, lex, cs_end - (cs_pos - 10), ply_cursor)
                                        directive_error(cs_location, cs_name)
                                        args_log.err_value(mem.literal(": color space unknown\n"))
                                        ffi.lml_free(mem.load_usize(cs_location))
                                    }
                                    visit_reset_arena = true
                                } else {
                                    let e_c1: i32 = ffi.lml_str_eq(dir, mem.literal("CoordinateSystem"))
                                    if e_c1 != 0 {
                                        let cs_nm1: usize = consume_string_arena(lex, arena)
                                        let st_cs1: usize = cur_state(ctx)
                                        if !coordsys_set(ctx, cs_nm1, st_cs1 + layout.PBRT_GFX_STATE_TRANSFORM, st_cs1 + layout.PBRT_GFX_STATE_END_TRANSFORM) {
                                            exit_tok_loop = 1
                                            break
                                        }
                                        visit_reset_arena = true
                                    } else {
                                        let e_c2: i32 = ffi.lml_str_eq(dir, mem.literal("CoordSysTransform"))
                                        if e_c2 == 0 {
                                            continue
                                        }
                                        let cs_nm2: usize = consume_string_arena(lex, arena)
                                        let st_cs2: usize = cur_state(ctx)
                                        coordsys_apply(ctx, cs_nm2, st_cs2)
                                        visit_reset_arena = true
                                    }
                                }
                            }
                        }
                        73 => {
                            let e_id: i32 = ffi.lml_str_eq(dir, mem.literal("Identity"))
                            if e_id != 0 {
                                let st_id: usize = cur_state(ctx)
                                let id_bits: i32 = mem.load_i32(st_id + layout.PBRT_GFX_STATE_ACTIVE_TRANSFORMS)
                                if (id_bits & 1) != 0 {
                                    linalg_shims.xform_identity(st_id + layout.PBRT_GFX_STATE_TRANSFORM)
                                }
                                if !((id_bits & 2) != 0) {
                                    continue
                                }
                                linalg_shims.xform_identity(st_id + layout.PBRT_GFX_STATE_END_TRANSFORM)
                                continue
                            }
                            var visit_do_inc: bool = false
                            let e_inc: i32 = ffi.lml_str_eq(dir, mem.literal("Include"))
                            var is_imp: bool = false
                            if e_inc != 0 {
                                is_imp = false
                                visit_do_inc = true
                            } else {
                                let e_imp: i32 = ffi.lml_str_eq(dir, mem.literal("Import"))
                                if e_imp != 0 {
                                    is_imp = true
                                    visit_do_inc = true
                                } else {
                                    let e_in: i32 = ffi.lml_str_eq(dir, mem.literal("Integrator"))
                                    if e_in == 0 {
                                        continue
                                    }
                                    if !keep_directive_location(ctx + layout.PBRT_PARSE_CTX_INTEGRATOR_LOCATION, path, lex, 10) {
                                        exit_tok_loop = 1
                                        break
                                    }
                                    let it_s: usize = consume_string_arena(lex, arena)
                                    if it_s == 0 {
                                        exit_tok_loop = 1
                                        break
                                    }
                                    parse_params(ctx, lex, pl, arena)
                                    let ik10: i32 = integrator_kind(it_s)
                                    if !keep_integrator(sc, ik10, it_s, pl) {
                                        exit_tok_loop = 1
                                        break
                                    }
                                    let sc_ls: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER_KIND
                                    let sc_ei: usize = sc + layout.PBRT_SCENE_EXTRA_INT
                                    let sc_ef: usize = sc + layout.PBRT_SCENE_EXTRA_FLOAT
                                    mem.store_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND, ik10)
                                    let md: i32 = lexer.pl_get_int(pl, mem.literal("maxdepth"), 5)
                                    mem.store_i32(sc + layout.PBRT_SCENE_MAX_DEPTH, md)
                                    mem.store_i32(sc_ei, 0)
                                    mem.store_f32(sc_ef, 0.0 as f32)
                                    let reg_v: i32 = lexer.pl_get_int(pl, mem.literal("regularize"), 0)
                                    let reg_i: i32 = (reg_v != 0) as i32
                                    mem.store_i32(sc + layout.PBRT_SCENE_REGULARIZE, reg_i)
                                    match ik10 {
                                        10 => {
                                            let skip: i32 = lexer.pl_get_int(pl, mem.literal("skipbad"), 1)
                                            mem.store_i32(sc_ei, (skip != 0) as i32)
                                        }
                                        0 => {
                                            mem.store_i32(sc_ei, reg_i)
                                        }
                                        1 => {
                                            mem.store_i32(sc_ei, reg_i)
                                        }
                                        2 => {
                                            let sl_v: i32 = lexer.pl_get_int(pl, mem.literal("samplelights"), 1)
                                            let sb_v: i32 = lexer.pl_get_int(pl, mem.literal("samplebsdf"), 1)
                                            let sl_off: bool = sl_v == 0
                                            let sb_off: bool = sb_v == 0
                                            let sl_bit: i32 = sl_off as i32
                                            mem.store_i32(sc_ei, sl_bit | (if sb_off { 2 } else { 0 }))
                                        }
                                        4 => {
                                            let cs_v: i32 = lexer.pl_get_int(pl, mem.literal("cossample"), 1)
                                            let ao_flag: i32 = (cs_v == 0) as i32
                                            let ao_md: f32 = lexer.pl_get_float(pl, mem.literal("maxdistance"), 0.0 as f32)
                                            mem.store_i32(sc_ei, ao_flag)
                                            mem.store_f32(sc_ef, ao_md)
                                        }
                                        7 => {
                                            let strategies = lexer.pl_get_int(pl, mem.literal("visualizestrategies"), 0)
                                            let weights = lexer.pl_get_int(pl, mem.literal("visualizeweights"), 0)
                                            let flags = ((strategies != 0) as i32) | (if weights != 0 { 2 } else { 0 })
                                            mem.store_i32(sc_ei, flags)
                                            if flags != 0 && md > 5 {
                                                mem.store_i32(sc + layout.PBRT_SCENE_MAX_DEPTH, 5)
                                            }
                                        }
                                        8 => {
                                            let mlt_bs: i32 = lexer.pl_get_int(pl, mem.literal("bootstrapsamples"), 100000)
                                            let mlt_sig: f32 = lexer.pl_get_float(pl, mem.literal("sigma"), 0.01 as f32)
                                            let mlt_nc: i32 = lexer.pl_get_int(pl, mem.literal("chains"), 1000)
                                            let mlt_lp: f32 = lexer.pl_get_float(pl, mem.literal("largestepprobability"), 0.3 as f32)
                                            mem.store_i32(sc + layout.PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED, mlt_nc)
                                            mem.store_f32(sc + layout.PBRT_SCENE_LARGE_STEP_PROBABILITY, mlt_lp)
                                            mem.store_i32(sc_ei, mlt_bs)
                                            mem.store_f32(sc_ef, mlt_sig)
                                            let mlt_mpp: i32 = lexer.pl_get_int(pl, mem.literal("mutationsperpixel"), 100)
                                            mem.store_i32(ctx + layout.PBRT_PARSE_CTX_MLT_MUTATIONS_PER_PIXEL, mlt_mpp)
                                        }
                                        9 => {
                                            select_seed(pl, sc + layout.PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED, ctx + layout.PBRT_PARSE_CTX_HAS_SPPM_SEED)
                                            let sppm_ppi: i32 = lexer.pl_get_int(pl, mem.literal("photonsperiteration"), 0)
                                            let sppm_rad: f32 = lexer.pl_get_float(pl, mem.literal("radius"), 1.0 as f32)
                                            mem.store_i32(sc_ei, sppm_ppi)
                                            mem.store_f32(sc_ef, sppm_rad)
                                        }
                                        _ => {
                                        }
                                    }
                                    let ls_s: usize = lexer.pl_get_str(pl, mem.literal("lightsampler"), 0)
                                    if ls_s != 0 {
                                        let lsu: i32 = ffi.lml_str_eq(ls_s, mem.literal("uniform"))
                                        let lsp: i32 = ffi.lml_str_eq(ls_s, mem.literal("power"))
                                        let blsu: bool = lsu != 0
                                        let blsp: bool = lsp != 0
                                        let lse: i32 = ffi.lml_str_eq(ls_s, mem.literal("exhaustive"))
                                        let lsk: i32 = if blsp { 1 } else { if blsu { 0 } else { if lse != 0 { 3 } else { 2 } } }
                                        mem.store_i32(sc_ls, lsk)
                                    }
                                    visit_reset_arena = true
                                }
                            }
                            if visit_do_inc {
                                inc_fn = consume_string(lex)
                                if inc_fn == 0 {
                                    exit_tok_loop = 1
                                    break
                                }
                                let root_dir: usize = mem.load_usize(cdir_p)
                                let inc_root: usize = resolve_input(root_dir, inc_fn)
                                if inc_root == 0 {
                                    exit_tok_loop = 2
                                    break
                                }
                                let root_ex: i32 = ffi.lml_fs_exists(inc_root)
                                var inc_full: usize = 0
                                if root_ex != 0 {
                                    inc_full = inc_root
                                } else {
                                    if depth > 0 {
                                        let same_dir: i32 = ffi.lml_str_eq(cur_file_dir, root_dir)
                                        if same_dir == 0 {
                                            let inc_cur: usize = scene.path_join_alloc(cur_file_dir, inc_fn)
                                            if inc_cur != 0 {
                                                let cur_ex: i32 = ffi.lml_fs_exists(inc_cur)
                                                if cur_ex != 0 {
                                                    ffi.lml_free(inc_root)
                                                    inc_full = inc_cur
                                                } else {
                                                    ffi.lml_free(inc_cur)
                                                    inc_full = inc_root
                                                }
                                            } else {
                                                inc_full = inc_root
                                            }
                                        } else {
                                            inc_full = inc_root
                                        }
                                    } else {
                                        inc_full = inc_root
                                    }
                                }
                                var imp_sp_v: i32 = 0
                                var imp_xf_v: i32 = 0
                                var imp_ob_v: i32 = 0
                                var imp_pr_v: usize = 0
                                var imp_st_ptr: usize = 0
                                if is_imp {
                                    let imp_sp_s: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_GRAPHICS_DEPTH)
                                    let imp_xf_s: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_TRANSFORM_DEPTH)
                                    let imp_ob_s: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_IN_OBJECT_DEF)
                                    let imp_pr_s: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_PROTO)
                                    let imp_st_s: usize = ctx + layout.PBRT_PARSE_CTX_GRAPHICS_STACK + imp_sp_s as i64 as usize * layout.PBRT_GFX_STATE_SIZE
                                    mem.copy(imp_saved_st, imp_st_s, layout.PBRT_GFX_STATE_SIZE as i64 as usize)
                                    imp_sp_v = imp_sp_s
                                    imp_xf_v = imp_xf_s
                                    imp_ob_v = imp_ob_s
                                    imp_pr_v = imp_pr_s
                                    imp_st_ptr = imp_st_s
                                } else {
                                    imp_sp_v = 0
                                    imp_xf_v = 0
                                    imp_ob_v = 0
                                    imp_pr_v = 0
                                    imp_st_ptr = 0
                                }
                                let inc_ok: i32 = parse_stream(ctx, inc_full, depth + 1)
                                ffi.lml_free(inc_full)
                                ffi.lml_free(inc_fn)
                                if is_imp {
                                    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_GRAPHICS_DEPTH, imp_sp_v)
                                    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_TRANSFORM_DEPTH, imp_xf_v)
                                    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_IN_OBJECT_DEF, imp_ob_v)
                                    mem.store_usize(ctx + layout.PBRT_PARSE_CTX_CURRENT_PROTO, imp_pr_v)
                                    mem.copy(imp_st_ptr, imp_saved_st, layout.PBRT_GFX_STATE_SIZE as i64 as usize)
                                }
                                if inc_ok != 0 {
                                    continue
                                }
                                exit_tok_loop = 1
                                break
                            }
                        }
                        76 => {
                            let e_ls: i32 = ffi.lml_str_eq(dir, mem.literal("LightSource"))
                            if e_ls == 0 {
                                let e_la: i32 = ffi.lml_str_eq(dir, mem.literal("LookAt"))
                                if e_la == 0 {
                                    continue
                                }
                                let ex: f32 = lexer.lex_next_f32(lex)
                                let ey: f32 = lexer.lex_next_f32(lex)
                                let ez: f32 = lexer.lex_next_f32(lex)
                                let lx: f32 = lexer.lex_next_f32(lex)
                                let ly: f32 = lexer.lex_next_f32(lex)
                                let lz: f32 = lexer.lex_next_f32(lex)
                                let ux: f32 = lexer.lex_next_f32(lex)
                                let uy: f32 = lexer.lex_next_f32(lex)
                                let uz: f32 = lexer.lex_next_f32(lex)
                                let ev: rec.Vec3f = linalg_shims.vec3_make(ex, ey, ez)
                                let lv: rec.Vec3f = linalg_shims.vec3_make(lx, ly, lz)
                                let uv: rec.Vec3f = linalg_shims.vec3_make(ux, uy, uz)
                                // Separately normalizing proportional vectors can invent a nonzero
                                // cross product. Check the original inputs without losing tiny products.
                                let view_delta = linalg_shims.vec3_sub(lv, ev)
                                let view_axis = intersection.cross_for_direction(uv, view_delta)
                                if !linalg_shims.try_xform_look_at(ev, lv, uv, xf) || !(linalg_shims.vec3_len_sq(view_axis) > 0.0) {
                                    invalid_inverse(ctx, xf)
                                }
                                ctm_concat(ctx, xf)
                                continue
                            }
                            let lt_s: usize = consume_string_arena(lex, arena)
                            parse_params(ctx, lex, pl, arena)
                            let obj_ls: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_IN_OBJECT_DEF)
                            let not_obj_ls: bool = obj_ls == 0
                            if (lt_s != 0) && not_obj_ls {
                                let light_ok: bool = handle_light(ctx, lt_s, pl)
                                if !light_ok {
                                    exit_tok_loop = 1
                                    break
                                }
                                visit_reset_arena = true
                            } else {
                                visit_reset_arena = true
                            }
                        }
                        82 => {
                            let e_rot: i32 = ffi.lml_str_eq(dir, mem.literal("Rotate"))
                            if e_rot != 0 {
                                let ang: f32 = lexer.lex_next_f32(lex)
                                let ax: f32 = lexer.lex_next_f32(lex)
                                let ay: f32 = lexer.lex_next_f32(lex)
                                let az: f32 = lexer.lex_next_f32(lex)
                                let av: rec.Vec3f = linalg_shims.vec3_make(ax, ay, az)
                                linalg_shims.xform_rotate_deg(ang, av, xf)
                                if !(linalg_shims.vec3_len_sq(av) > 0.0) || !camera_finite3(av) {
                                    invalid_inverse(ctx, xf)
                                }
                                ctm_concat(ctx, xf)
                                continue
                            }
                            let e_rev: i32 = ffi.lml_str_eq(dir, mem.literal("ReverseOrientation"))
                            if e_rev == 0 {
                                continue
                            }
                            let st_rv: usize = cur_state(ctx)
                            let rvp: usize = st_rv + layout.PBRT_GFX_STATE_REVERSE_ORIENTATION
                            let rv0: i32 = mem.load_i32(rvp)
                            mem.store_i32(rvp, rv0 ^ 1)
                            continue
                        }
                        87 => {
                            let e_wb: i32 = ffi.lml_str_eq(dir, mem.literal("WorldBegin"))
                            if e_wb == 0 {
                                continue
                            }
                            let wb_ok: i32 = commit_camera_film(ctx)
                            if wb_ok == 0 {
                                exit_tok_loop = 1
                                break
                            }
                            mem.store_i32(ctx + layout.PBRT_PARSE_CTX_IN_WORLD, 1)
                            let st_wb: usize = cur_state(ctx)
                            linalg_shims.xform_identity(st_wb + layout.PBRT_GFX_STATE_TRANSFORM)
                            linalg_shims.xform_identity(st_wb + layout.PBRT_GFX_STATE_END_TRANSFORM)
                            mem.store_i32(st_wb + layout.PBRT_GFX_STATE_ACTIVE_TRANSFORMS, 3)
                            if !coordsys_set(ctx, mem.literal("world"), st_wb + layout.PBRT_GFX_STATE_TRANSFORM, st_wb + layout.PBRT_GFX_STATE_END_TRANSFORM) {
                                exit_tok_loop = 1
                                break
                            }
                            continue
                        }
                        70 => {
                            let e_fm: i32 = ffi.lml_str_eq(dir, mem.literal("Film"))
                            if e_fm == 0 {
                                continue
                            }
                            let ft_s: usize = consume_string_arena(lex, arena)
                            parse_params(ctx, lex, pl, arena)
                            let is_gb: i32 = ffi.lml_str_eq(ft_s, mem.literal("gbuffer"))
                            let is_sp_f: i32 = ffi.lml_str_eq(ft_s, mem.literal("spectral"))
                            let bgb: bool = is_gb != 0
                            let bsp_f: bool = is_sp_f != 0
                            let fk_fin: i32 = if bsp_f { 2 } else { bgb as i32 }
                            let savefp16: i32 = lexer.pl_get_int(pl, mem.literal("savefp16"), 1)
                            let exr_flag: i32 = if savefp16 == 0 { 8 } else { 0 }
                            let coords: usize = lexer.pl_get_str(pl, mem.literal("coordinatesystem"), mem.literal("camera"))
                            let camera_eq: i32 = ffi.lml_str_eq(coords, mem.literal("camera"))
                            let world_eq: i32 = ffi.lml_str_eq(coords, mem.literal("world"))
                            let world_out: bool = world_eq != 0
                            let reject_coord: bool = bgb && ((camera_eq | world_eq) == 0)
                            let coord_bits: i32 = if reject_coord { 1024 } else { if world_out { 512 } else { 0 } }
                            mem.store_i32(ctx + layout.PBRT_PARSE_CTX_FILM_FLAGS, (fk_fin | exr_flag) | coord_bits)
                            let st_film: usize = cur_state(ctx)
                            let f_cs_val: usize = mem.load_usize(st_film + layout.PBRT_GFX_STATE_RGB_SPACE)
                            let buckets: i32 = lexer.pl_get_int(pl, mem.literal("nbuckets"), 16)
                            let lambda_min: f32 = lexer.pl_get_float(pl, mem.literal("lambdamin"), 360.0 as f32)
                            let lambda_max: f32 = lexer.pl_get_float(pl, mem.literal("lambdamax"), 830.0 as f32)
                            let fo1: rec.FilmOptions = vec.with_film_options_1(rec.zero_film_options(), f_cs_val)
                            let fo2: rec.FilmOptions = vec.with_film_options_2(fo1, buckets)
                            let fo3: rec.FilmOptions = vec.with_film_options_3(fo2, lambda_min)
                            let fo4: rec.FilmOptions = vec.with_film_options_4(fo3, lambda_max)
                            codec.write_film_options(ctx + layout.PBRT_PARSE_CTX_FILM_OPTIONS, fo4)
                            let fn_f: usize = lexer.pl_get_str(pl, mem.literal("filename"), 0)
                            if fn_f != 0 {
                                let sc_of: usize = sc + layout.PBRT_SCENE_OUTPUT_FILENAME
                                let old_of: usize = mem.load_usize(sc_of)
                                ffi.lml_free(old_of)
                                let dup_of: usize = scene.strdup(fn_f)
                                mem.store_usize(sc_of, dup_of)
                            }
                            let xr: i32 = lexer.pl_get_int(pl, mem.literal("xresolution"), 1280)
                            let yr: i32 = lexer.pl_get_int(pl, mem.literal("yresolution"), 720)
                            let mc: f32 = lexer.pl_get_float(pl, mem.literal("maxcomponentvalue"), mem.f32_from_bits(0x7f800000))
                            let f_iso: f32 = lexer.pl_get_float(pl, mem.literal("iso"), 100.0 as f32)
                            let f_diag: f32 = lexer.pl_get_float(pl, mem.literal("diagonal"), 35.0 as f32)
                            mem.store_f32(ctx + layout.PBRT_PARSE_CTX_FILM_DIAGONAL, f_diag)
                            let f_wb0: f32 = lexer.pl_get_float(pl, mem.literal("whitebalance"), 0.0 as f32)
                            let f_sens: usize = lexer.pl_get_str(pl, mem.literal("sensor"), mem.literal("cie1931"))
                            let f_sid: i32 = film_camera.film_lookup_sensor_id(f_sens)
                            let is_cie: i32 = ffi.lml_str_eq(f_sens, mem.literal("cie1931"))
                            let not_cie: bool = is_cie == 0
                            let f_wb: f32 = if not_cie && (f_wb0 == 0.0 as f32) { 6500.0 as f32 } else { f_wb0 }
                            mem.store_i32(ctx + layout.PBRT_PARSE_CTX_FILM_WIDTH, xr)
                            mem.store_i32(ctx + layout.PBRT_PARSE_CTX_FILM_HEIGHT, yr)
                            mem.store_f32(ctx + layout.PBRT_PARSE_CTX_MAX_COMPONENT, mc)
                            mem.store_f32(ctx + layout.PBRT_PARSE_CTX_FILM_ISO, f_iso)
                            mem.store_f32(ctx + layout.PBRT_PARSE_CTX_WHITE_BALANCE, f_wb)
                            mem.store_i32(ctx + layout.PBRT_PARSE_CTX_SENSOR_ID, f_sid)
                            let f_hc: usize = ctx + layout.PBRT_PARSE_CTX_HAS_CROP
                            let f_hpb: usize = ctx + layout.PBRT_PARSE_CTX_HAS_PIXEL_BOUNDS
                            mem.store_i32(f_hc, 0)
                            mem.store_i32(f_hpb, 0)
                            let cwf: usize = lexer.pl_get_floats(pl, mem.literal("cropwindow"), arr_cnt)
                            let cwc: i32 = mem.load_i32(arr_cnt)
                            let hcw: bool = cwf != 0
                            if hcw && (cwc >= 4) {
                                let cw0: f32 = mem.load_f32(cwf)
                                let cw1: f32 = mem.load_f32(cwf + 4)
                                let cw2: f32 = mem.load_f32(cwf + 8)
                                let cw3: f32 = mem.load_f32(cwf + 12)
                                mem.store_i32(f_hc, 1)
                                mem.store_f32(ctx + layout.PBRT_PARSE_CTX_CROP_X0, cw0)
                                mem.store_f32(ctx + layout.PBRT_PARSE_CTX_CROP_X1, cw1)
                                mem.store_f32(ctx + layout.PBRT_PARSE_CTX_CROP_Y0, cw2)
                                mem.store_f32(ctx + layout.PBRT_PARSE_CTX_CROP_Y1, cw3)
                            }
                            let pbi: usize = lexer.pl_get_ints(pl, mem.literal("pixelbounds"), arr_cnt)
                            let pbc: i32 = mem.load_i32(arr_cnt)
                            let hpb: bool = pbi != 0
                            if hpb && (pbc >= 4) {
                                let pb0: i32 = mem.load_i32(pbi)
                                let pb1: i32 = mem.load_i32(pbi + 4)
                                let pb2: i32 = mem.load_i32(pbi + 8)
                                let pb3: i32 = mem.load_i32(pbi + 12)
                                mem.store_i32(f_hpb, 1)
                                mem.store_i32(ctx + layout.PBRT_PARSE_CTX_PIXEL_X0, pb0)
                                mem.store_i32(ctx + layout.PBRT_PARSE_CTX_PIXEL_X1, pb1)
                                mem.store_i32(ctx + layout.PBRT_PARSE_CTX_PIXEL_Y0, pb2)
                                mem.store_i32(ctx + layout.PBRT_PARSE_CTX_PIXEL_Y1, pb3)
                            }
                            visit_reset_arena = true
                        }
                        80 => {
                            let e_pf: i32 = ffi.lml_str_eq(dir, mem.literal("PixelFilter"))
                            if e_pf == 0 {
                                continue
                            }
                            let pf_s: usize = consume_string_arena(lex, arena)
                            parse_params(ctx, lex, pl, arena)
                            let flt: usize = ctx + layout.PBRT_PARSE_CTX_FILM_FILTER
                            let fb: i32 = ffi.lml_str_eq(pf_s, mem.literal("box"))
                            let ft: i32 = ffi.lml_str_eq(pf_s, mem.literal("triangle"))
                            let fg: i32 = ffi.lml_str_eq(pf_s, mem.literal("gaussian"))
                            let fm: i32 = ffi.lml_str_eq(pf_s, mem.literal("mitchell"))
                            let fs2: i32 = ffi.lml_str_eq(pf_s, mem.literal("sinc"))
                            let bfb: bool = fb != 0
                            let bft: bool = ft != 0
                            let bfg: bool = fg != 0
                            let bfm: bool = fm != 0
                            let bfs: bool = fs2 != 0
                            let fk4: i32 = if bfg { 2 } else { if bft { 1 } else { if bfb { 0 } else { 2 } } }
                            mem.store_i32(flt + layout.PBRT_FILTER_KIND, if bfs { 4 } else { if bfm { 3 } else { fk4 } })
                            let dr: f32 = if bfb { 0.5 as f32 } else { 1.5 as f32 }
                            let dr2: f32 = if bft { 2.0 as f32 } else { dr }
                            let dr3: f32 = if bfm { 2.0 as f32 } else { dr2 }
                            let dr4: f32 = if bfs { 4.0 as f32 } else { dr3 }
                            let rad_f: f32 = lexer.pl_get_float(pl, mem.literal("radius"), dr4)
                            let xrad: f32 = lexer.pl_get_float(pl, mem.literal("xradius"), rad_f)
                            let yrad: f32 = lexer.pl_get_float(pl, mem.literal("yradius"), rad_f)
                            mem.store_f32(flt + layout.PBRT_FILTER_RADIUS_X, xrad)
                            mem.store_f32(flt + layout.PBRT_FILTER_RADIUS_Y, yrad)
                            let sig: f32 = lexer.pl_get_float(pl, mem.literal("sigma"), 0.5 as f32)
                            let mB: f32 = lexer.pl_get_float(pl, mem.literal("B"), 0.33333334 as f32)
                            let mC: f32 = lexer.pl_get_float(pl, mem.literal("C"), 0.33333334 as f32)
                            let tau: f32 = lexer.pl_get_float(pl, mem.literal("tau"), 3.0 as f32)
                            let p0_f0: f32 = if bfm { mB } else { sig }
                            let p0_f: f32 = if bfs { tau } else { p0_f0 }
                            mem.store_f32(flt + layout.PBRT_FILTER_PARAM_A, p0_f)
                            mem.store_f32(flt + layout.PBRT_FILTER_PARAM_B, mC)
                            visit_reset_arena = true
                        }
                        _ => {
                            continue
                        }
                    }
                    if visit_reset_arena {
                        lexer.pl_arena_reset(arena)
                        continue
                    }
                }
                lexer.lex_consume(lex)
            }
            match exit_tok_loop {
                0 => {
                    mem.store_usize(inc_slot, 0)
                    ffi.lml_free(norm_path)
                    mem.store_usize(cdir_p, old_dir)
                    ffi.lml_free(cur_file_dir)
                    lexer.lex_free(lex)
                    ffi.lml_free(buf)
                    return 1
                }
                1 => {
                }
                2 => {
                    ffi.lml_free(inc_fn)
                }
                3 => {
                    args_log.err_value(mem.literal("Expected a numeric option value.\n"))
                }
                4 => {
                    args_log.err_value(mem.literal("Unknown rendercoordsys option.\n"))
                }
                5 => {
                    args_log.err_value(mem.literal("Expected a true or false jitter option.\n"))
                }
                6 => {
                    args_log.err_value(mem.literal("Invalid ActiveTransform argument.\n"))
                }
                _ => {
                    args_log.err_value(mem.literal("Invalid sampler randomization or stratified grid.\n"))
                }
            }
            mem.store_usize(inc_slot, 0)
            ffi.lml_free(norm_path)
            mem.store_usize(cdir_p, old_dir)
            ffi.lml_free(cur_file_dir)
            lexer.lex_free(lex)
            ffi.lml_free(buf)
            return 0
        }
    }
    ffi.lml_free(norm_path)
    return 0
}

pub fn parse_scene_file(path: usize, scene_2: usize) -> i32 {
    return parse_scene_in_space(path, scene_2, RENDER_CAMERA_WORLD)
}

// A scene Option may override this initial space while parsing the file.
pub fn parse_scene_in_space(path: usize, scene_2: usize, initial_space: i32) -> i32 {
    return parse_scene_files([path], scene_2, initial_space)
}

// Top-level files share one scene builder. Each parse_stream call establishes
// its own root directory and Include chain. Finalize deferred work only once.
pub fn parse_scene_files(paths: [usize], scene_2: usize, initial_space: i32) -> i32 {
    if len(paths) == 0 {
        return 0
    }
    let ctx: usize = mem.stack(layout.PBRT_PARSE_CTX_SIZE, 16)
    mem.fill(ctx, 0, layout.PBRT_PARSE_CTX_SIZE as i64 as usize)
    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_RENDER_SPACE, initial_space)
    let init_cs: usize = spectrum.colorspace_srgb()
    let init_ph: f32 = spectrum.colorspace_illuminant_photometric(init_cs)
    if !(init_ph > 0.0 as f32) {
        rgb2spec_init.colorspace_init_builtins()
    }
    mem.store_usize(ctx, scene_2)
    let default_sd: i32 = mem.load_i32(scene_2 + layout.PBRT_SCENE_SEED)
    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_DEFAULT_SEED, default_sd)
    let arena_p: usize = ctx + layout.PBRT_PARSE_CTX_PARAM_ARENA
    lexer.pl_arena_init(arena_p)
    let st0: usize = ctx + layout.PBRT_PARSE_CTX_GRAPHICS_STACK
    linalg_shims.xform_identity(st0 + layout.PBRT_GFX_STATE_TRANSFORM)
    mem.store_i32(st0 + layout.PBRT_GFX_STATE_ACTIVE_TRANSFORMS, 3)
    linalg_shims.xform_identity(st0 + layout.PBRT_GFX_STATE_END_TRANSFORM)
    mem.store_f32(st0 + layout.PBRT_GFX_STATE_AREA_POWER, -1.0 as f32)
    mem.store_i32(st0 + layout.PBRT_GFX_STATE_INSIDE_MEDIUM, -1)
    mem.store_i32(st0 + layout.PBRT_GFX_STATE_OUTSIDE_MEDIUM, -1)
    linalg_shims.xform_identity(ctx + layout.PBRT_PARSE_CTX_WORLD_FROM_RENDER)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_TRANSFORM_START_TIME, 0.0 as f32)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_TRANSFORM_END_TIME, 1.0 as f32)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_DISPLACEMENT_EDGE_SCALE, mem.load_f32(data.disp_edge_scale()))
    linalg_shims.xform_identity(ctx + layout.PBRT_PARSE_CTX_WORLD_FROM_CAMERA)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_CAMERA_FOV, 90.0 as f32)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_FOCAL_DISTANCE, 1e6 as f32)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_SHUTTER_CLOSE, 1.0 as f32)
    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_CAMERA_MEDIUM, -1)
    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_FILM_WIDTH, 1280)
    mem.store_i32(ctx + layout.PBRT_PARSE_CTX_FILM_HEIGHT, 720)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_MAX_COMPONENT, mem.f32_from_bits(0x7f800000))
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_FILM_ISO, 100.0 as f32)
    mem.store_f32(ctx + layout.PBRT_PARSE_CTX_FILM_DIAGONAL, 35.0 as f32)
    film_camera.filter_init_default(ctx + layout.PBRT_PARSE_CTX_FILM_FILTER)
    let base = scene_2 + layout.PBRT_SCENE_BASE_DIR
    var ok_value: i32 = 1
    for path in paths {
        if path == 0 {
            ok_value = 0
            break
        }
        let directory = scene.path_dirname_alloc(path)
        if directory == 0 {
            ok_value = 0
            break
        }
        ffi.lml_free(mem.load_usize(base))
        mem.store_usize(base, directory)
        if parse_stream(ctx, path, 0) == 0 {
            if len(paths) > 1 {
                args_log.err_value(path)
                args_log.err_value(mem.literal(": unable to load scene input\n"))
            }
            ok_value = 0
            break
        }
    }
    if ok_value != 0 {
        ok_value = validate_integrator(ctx, scene_2)
    }
    // CPU dispatch diagnoses unknown names only after the final wavefront
    // option is known. Pass ownership of the source prefix to the scene.
    let location = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_INTEGRATOR_LOCATION)
    if ok_value != 0 && location != 0 && mem.load_i32(scene_2 + layout.PBRT_SCENE_INTEGRATOR_KIND) < 0 {
        mem.store_usize(scene_2 + layout.PBRT_SCENE_INTEGRATOR_LOCATION, location)
    } else {
        ffi.lml_free(location)
    }
    let iw: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_IN_WORLD)
    let ok_p: bool = ok_value != 0
    var final_ok: i32 = 0
    if ok_p && (iw == 0) {
        let lc_ok: i32 = commit_camera_film(ctx)
        final_ok = lc_ok
    } else {
        final_ok = ok_value
    }
    ffi.lml_free(mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CAMERA_LOCATION))
    var parsed: i32 = 0
    if final_ok != 0 {
        resolve_seeds(ctx, scene_2)
        if finalize_deferred_plys(ctx) {
            finalize_deferred_textures(ctx)
            finalize_deferred_displacements(ctx)
            finalize_deferred_protos(ctx)
            parsed = expand_area_lights(scene_2)
        }
    }
    let ta: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_TEXTURES)
    let tc: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_TEXTURES)
    let ma: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_MATERIALS)
    let mc: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_MATERIALS)
    let da: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_NAMED_MEDIA)
    let dc: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_MEDIA)
    name_table_free(ta, tc)
    name_table_free(ma, mc)
    name_table_free(da, dc)
    ply_queue_free(ctx)
    disp_queue_free(ctx)
    mip_cache_free(ctx)
    ffi.lml_free(mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CAMERA_APERTURE_PATH))
    ffi.lml_free(mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CAMERA_LENS_PATH))
    ffi.lml_free(mem.load_usize(ctx + layout.PBRT_PARSE_CTX_CAMERA_MOTION))
    coordsys_free(ctx)
    lexer.pl_arena_free(arena_p)
    return parsed
}

// Named coordinate systems snapshot the entire TransformSet, even when
// only the start or end transform is currently active.
fn coordsys_find(ctx: usize, name: usize) -> usize {
    let table = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_COORDINATE_SYSTEMS)
    let count = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_SYSTEMS)
    var i: i32 = 0
    while i < count {
        let item = table + i as usize * layout.NAMED_COORD_SYS_SIZE
        if ffi.lml_str_eq(mem.load_usize(item), name) != 0 {
            return item
        }
        i = i + 1
    }
    return 0
}

fn coordsys_set(ctx: usize, name: usize, start: usize, finish: usize) -> bool {
    if name == 0 {
        return false
    }
    var item = coordsys_find(ctx, name)
    if item == 0 {
        let table = ctx + layout.PBRT_PARSE_CTX_COORDINATE_SYSTEMS
        let count = ctx + layout.PBRT_PARSE_CTX_N_SYSTEMS
        let capacity = ctx + layout.PBRT_PARSE_CTX_CAP_SYSTEMS
        let n = mem.load_i32(count)
        let cap = mem.load_i32(capacity)
        if n >= cap {
            if cap >= 1073741823 {
                return false
            }
            let new_cap: i32 = if cap > 0 { cap * 2 } else { 8 }
            let old = mem.load_usize(table)
            let next = ffi.lml_alloc(new_cap as i64 * layout.NAMED_COORD_SYS_SIZE as i64)
            if next == 0 {
                return false
            }
            if n > 0 {
                mem.copy(next, old, n as usize * layout.NAMED_COORD_SYS_SIZE)
            }
            ffi.lml_free(old)
            mem.store_usize(table, next)
            mem.store_i32(capacity, new_cap)
        }
        let copy = scene.strdup(name)
        if copy == 0 {
            return false
        }
        item = mem.load_usize(table) + n as usize * layout.NAMED_COORD_SYS_SIZE
        mem.store_usize(item, copy)
        mem.store_i32(count, n + 1)
    }
    mem.copy(item + layout.NAMED_COORD_SYS_TRANSFORM, start, layout.TRANSFORM_SIZE)
    mem.copy(item + layout.NAMED_COORD_SYS_END_TRANSFORM, finish, layout.TRANSFORM_SIZE)
    return true
}

fn coordsys_apply(ctx: usize, name: usize, state: usize) {
    if name == 0 {
        return
    }
    let item = coordsys_find(ctx, name)
    if item != 0 {
        mem.copy(state + layout.PBRT_GFX_STATE_TRANSFORM, item + layout.NAMED_COORD_SYS_TRANSFORM, layout.TRANSFORM_SIZE)
        mem.copy(state + layout.PBRT_GFX_STATE_END_TRANSFORM, item + layout.NAMED_COORD_SYS_END_TRANSFORM, layout.TRANSFORM_SIZE)
    }
}

fn coordsys_free(ctx: usize) {
    let tbl: usize = mem.load_usize(ctx + layout.PBRT_PARSE_CTX_COORDINATE_SYSTEMS)
    let n: i32 = mem.load_i32(ctx + layout.PBRT_PARSE_CTX_N_SYSTEMS)
    if tbl == 0 {
        return
    }
    var i: i32 = 0
    while i < n {
        let en: usize = mem.load_usize(tbl + i as i64 as usize * layout.NAMED_COORD_SYS_SIZE)
        ffi.lml_free(en)
        let i1: i32 = i + 1
        i = i1
    }
    ffi.lml_free(tbl)
}
